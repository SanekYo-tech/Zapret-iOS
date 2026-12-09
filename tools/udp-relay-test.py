#!/usr/bin/env python3
"""Compile and run the optional host-side UDP relay smoke test.

The relay is built for iOS by Xcode. This script is only for macOS review:
it compiles Tunnel/UDPRelay.c together with tools/udp-relay-check.c and runs
the resulting binary, which performs a SOCKS5 UDP ASSOCIATE handshake and
forwards one datagram through a local UDP echo server.

Usage:
    python3 tools/udp-relay-test.py
"""

from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    clang = shutil.which("clang")
    if clang is None:
        print("clang was not found. This test runs on macOS with Xcode tools.", file=sys.stderr)
        return 2

    with tempfile.TemporaryDirectory(prefix="zapret-udp-relay-") as tmp:
        binary = Path(tmp) / "udp-relay-check"
        compile_command = [
            clang,
            "-std=gnu99",
            "-Wall",
            "-Wextra",
            "-pthread",
            str(root / "Tunnel" / "UDPRelay.c"),
            str(root / "tools" / "udp-relay-check.c"),
            "-o",
            str(binary),
        ]
        print("+", " ".join(compile_command))
        subprocess.run(compile_command, check=True)
        subprocess.run([str(binary)], check=True)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
