#ifndef ZAPRET_UDP_RELAY_H
#define ZAPRET_UDP_RELAY_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * ZapretUDPRelay
 * --------------
 * A tiny SOCKS5 UDP ASSOCIATE server for the tunnel. hev-socks5-tunnel sends
 * UDP sessions here (socks5.udp-port), TCP keeps going to tpws.
 *
 * It can:
 *   - pass UDP datagrams through unchanged;
 *   - send fake QUIC / Discord voice / game datagrams first;
 *   - drop UDP/443 so apps fall back to TCP;
 *   - pad real QUIC datagrams (Flowseal's `udplen`).
 *
 * The server is single-threaded. It binds 127.0.0.1:port for the SOCKS5
 * control connection and for datagrams from hev. Outgoing sockets are
 * separate, so a datagram to the internet never has a loopback source.
 */

enum {
    ZUDP_MODE_OFF = 0,
    ZUDP_MODE_DIRECT = 1,
    ZUDP_MODE_FAKE = 2,
    ZUDP_MODE_BLOCK_QUIC = 3
};

/*
 * Starts the relay. Returns 0 on success, -1 on failure.
 * Repeated calls stop the previous instance.
 *
 * mode            ZUDP_MODE_* above.
 * quic_fake       send the QUIC fake before real UDP/443.
 * quic_padding    pad real UDP/443 datagrams up to pad_min..pad_max.
 * discord_voice   send the Discord fake on 19294-19344 and 50000-50100.
 * game_filter     send the game fake for addresses in ipset_path.
 * *_path          absolute paths, or NULL. Read once at start.
 * ipset_path      IPv4/CIDR text, one entry per line; NULL disables it.
 * log_path        append human-readable lines here; NULL disables logging.
 */
int zudp_start(int port, int mode, int ttl, int repeats,
               int quic_fake, int quic_padding, int pad_min, int pad_max,
               int discord_voice, int game_filter,
               const char *quic_path, const char *discord_path,
               const char *game_path, const char *ipset_path,
               const char *log_path);

/* Stops the relay and joins its thread. Safe to call when it is not running. */
void zudp_stop(void);

/* 1 while the poll loop runs. */
int zudp_is_running(void);

/* Datagrams forwarded from hev and replies sent back. Thread-safe. */
uint64_t zudp_packets_in(void);
uint64_t zudp_packets_out(void);

#ifdef __cplusplus
}
#endif

#endif /* ZAPRET_UDP_RELAY_H */
