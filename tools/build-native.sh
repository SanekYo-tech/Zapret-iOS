#!/bin/zsh
# Builds the C engines the tunnel extension links:
#   libtpws.a  zapret's tpws, with main() renamed tpws_main() so it runs on a thread
#   libhev.a   hev-socks5-tunnel (tun2socks): IP packets from the tunnel -> SOCKS5 -> tpws
#
# Output: Native/build/<platform>/lib*.a.
#   iphoneos:       arm64
#   iphonesimulator arm64 + x86_64 when the SDK still supports Intel
#
# Rebuilds only when a source file is newer than the library or when an
# expected architecture is missing.
set -euo pipefail
here=${0:A:h:h}
out="$here/Native/build"
min=18.0
tpws_src="$here/Vendor/zapret/tpws"
hev_src="$here/Vendor/hev-socks5-tunnel"

# Zapret patch: hev must know socks5.udp-port, otherwise UDP sessions go to
# tpws and are dropped. Fail early with a clear message instead of a mystery.
if ! grep -q "udp_port" "$hev_src/src/hev-config.h" ||
   ! grep -q 'strcmp (key, "udp-port")' "$hev_src/src/hev-config.c" ||
   ! grep -q 'srv->udp_port' "$hev_src/src/hev-socks5-session.c"; then
  echo "error: Vendor/hev-socks5-tunnel is missing the Zapret socks5.udp-port patch." >&2
  echo "       Restore the vendored tree from this repository (docs/HEV-PATCH.md)." >&2
  exit 1
fi

# True when a library is missing or older than the tpws sources.
tpws_dirty() {
  local lib=$1
  [[ ! -f $lib ]] && return 0
  [[ -n "$(find "$tpws_src" "$here/Native/ios_compat.c" "$here/Native/shim" \
            -newer "$lib" -type f \( -name '*.[ch]' -o -name '*.h' \) 2>/dev/null | head -1)" ]] && return 0
  [[ "$here/tools/build-native.sh" -nt $lib ]] && return 0
  return 1
}

# True when a library is missing or older than any hev source, including lwIP.
hev_dirty() {
  local lib=$1
  [[ ! -f $lib ]] && return 0
  [[ -n "$(find "$hev_src" -newer "$lib" -type f \( -name '*.[ch]' -o -name 'Makefile' \) 2>/dev/null | head -1)" ]] && return 0
  [[ "$here/tools/build-native.sh" -nt $lib ]] && return 0
  return 1
}

has_arch() {
  [[ -f $1 ]] && xcrun lipo -info "$1" 2>/dev/null | grep -q "$2"
}

# The simulator SDK on newer Xcode may refuse x86_64. Probe it once.
sim_archs=(arm64)
if echo 'int x;' | xcrun --sdk iphonesimulator clang -arch x86_64 -x c \
     -c -o /dev/null - >/dev/null 2>&1; then
  sim_archs+=(x86_64)
fi

build_tpws_one() {
  local sdk=$1 arch=$2 dest=$3
  local obj="$out/$sdk/tpws-obj-$arch"
  local -a cc
  cc=(xcrun --sdk "$sdk" clang -arch "$arch")
  if [[ $sdk == iphoneos ]]; then
    cc+=(-miphoneos-version-min=$min)
  else
    cc+=(-mios-simulator-version-min=$min)
  fi
  echo "building tpws for $sdk/$arch"
  rm -rf "$obj"; mkdir -p "$obj"
  local f
  for f in "$tpws_src"/*.c "$tpws_src"/epoll-shim/src/*.c "$here/Native/ios_compat.c"; do
    "${cc[@]}" -std=gnu99 -Os -ffunction-sections -fdata-sections \
      -Wno-address-of-packed-member -Wno-deprecated-declarations \
      -Dmain=tpws_main -DZAPRET_IOS \
      -I"$here/Native/shim" -I"$tpws_src/epoll-shim/include" -I"$tpws_src/macos" \
      -c "$f" -o "$obj/$(basename ${f:h})-$(basename $f .c).o"
  done
  rm -f "$dest"
  xcrun libtool -static -o "$dest" "$obj"/*.o 2>/dev/null
  rm -rf "$obj"
}

build_hev_one() {
  local sdk=$1 arch=$2 dest=$3
  local work="$out/$sdk/hev-work-$arch"
  local flags="-arch $arch"
  if [[ $sdk == iphoneos ]]; then
    flags+=" -miphoneos-version-min=$min"
  else
    flags+=" -mios-simulator-version-min=$min"
  fi
  echo "building hev for $sdk/$arch"
  rm -rf "$work"; mkdir -p "$work"
  rsync -a --exclude .git "$hev_src/" "$work/"
  make -s -C "$work" PP="xcrun --sdk $sdk clang" CC="xcrun --sdk $sdk clang" \
    CFLAGS="$flags -O2" LFLAGS="$flags" static >/dev/null
  rm -f "$dest"
  xcrun libtool -static -o "$dest" "$work/bin/libhev-socks5-tunnel.a" \
    "$work/third-part/lwip/bin/liblwip.a" \
    "$work/third-part/yaml/bin/libyaml.a" \
    "$work/third-part/hev-task-system/bin/libhev-task-system.a" 2>/dev/null
  rm -rf "$work"
}

merge_libs() {
  local dest=$1; shift
  local slices=("$@")
  rm -f "$dest"
  if (( ${#slices} == 1 )); then
    cp "${slices[1]}" "$dest"
  else
    xcrun lipo -create "${slices[@]}" -output "$dest"
  fi
  rm -f "${slices[@]}"
}

for sdk in iphoneos iphonesimulator; do
  dest="$out/$sdk"
  mkdir -p "$dest"
  if [[ $sdk == iphoneos ]]; then
    archs=(arm64)
  else
    archs=("${sim_archs[@]}")
  fi

  need_tpws=0
  tpws_dirty "$dest/libtpws.a" && need_tpws=1
  for arch in $archs; do
    has_arch "$dest/libtpws.a" "$arch" || need_tpws=1
  done
  if (( need_tpws )); then
    slices=()
    for arch in $archs; do
      slice="$dest/libtpws-$arch.a"
      build_tpws_one "$sdk" "$arch" "$slice"
      slices+=("$slice")
    done
    merge_libs "$dest/libtpws.a" "${slices[@]}"
  fi

  need_hev=0
  hev_dirty "$dest/libhev.a" && need_hev=1
  for arch in $archs; do
    has_arch "$dest/libhev.a" "$arch" || need_hev=1
  done
  if (( need_hev )); then
    slices=()
    for arch in $archs; do
      slice="$dest/libhev-$arch.a"
      build_hev_one "$sdk" "$arch" "$slice"
      slices+=("$slice")
    done
    merge_libs "$dest/libhev.a" "${slices[@]}"
  fi
done

echo "native libraries ready in $out (simulator arches: ${sim_archs[*]})"
