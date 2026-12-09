/*
 * Host-side smoke test for Tunnel/UDPRelay.c.
 *
 * Builds and runs on macOS:
 *   clang -std=gnu99 -Wall -Wextra -Werror -pthread \
 *     Tunnel/UDPRelay.c tools/udp-relay-check.c -o /tmp/udp-relay-check
 *   /tmp/udp-relay-check
 *
 * Coverage:
 *   - SOCKS5 UDP ASSOCIATE handshake over IPv4.
 *   - Two concurrent clients sending to the same echo destination: each gets
 *     its own reply. This is the regression test for the old destination-keyed
 *     flow table, which would route both replies to the last client.
 *   - Malformed and domain-addressed UDP datagrams are dropped.
 *   - A domain-addressed control request is rejected with REP=8 and closed.
 *   - IPv6 destination round trip when ::1 is available (clear SKIP otherwise).
 *   - BLOCK_QUIC drops UDP/443 while allowing other traffic.
 *   - FAKE mode sends game fakes only for the first three datagrams.
 *   - Start/stop/restart and the in/out counters.
 */

#include "../Tunnel/UDPRelay.h"

#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#ifdef __APPLE__
#define TEST_SET_SIN_LEN(sin) ((sin)->sin_len = (uint8_t)sizeof (*(sin)))
#define TEST_SET_SIN6_LEN(sin6) ((sin6)->sin6_len = (uint8_t)sizeof (*(sin6)))
#else
#define TEST_SET_SIN_LEN(sin) ((void)(sin))
#define TEST_SET_SIN6_LEN(sin6) ((void)(sin6))
#endif

#define TEST_FAKE_REPEATS 2
#define TEST_FAKE_TEXTS 5
#define TEST_FAKE_BUDGET 3
#define TEST_FAKE_TEXT "ZAPRET-GAME-FAKE-PAYLOAD"

typedef struct {
    int fd;
    volatile int stop;
    pthread_t thread;
    int thread_started;
} echo_server;

static int
wait_fd (int fd, short events, int timeout_ms)
{
    struct pollfd pfd;
    int res;

    pfd.fd = fd;
    pfd.events = events;
    pfd.revents = 0;

    do {
        res = poll (&pfd, 1, timeout_ms);
    } while (res < 0 && errno == EINTR);

    if (res <= 0)
        return -1;
    if (pfd.revents & (POLLERR | POLLNVAL))
        return -1;
    return 0;
}

static int
send_all (int fd, const void *buffer, size_t len)
{
    const uint8_t *data = buffer;

    while (len > 0) {
        ssize_t n = send (fd, data, len, 0);
        if (n > 0) {
            data += n;
            len -= (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            return -1;
        }
    }
    return 0;
}

static int
recv_exact (int fd, void *buffer, size_t len, int timeout_ms)
{
    uint8_t *data = buffer;

    while (len > 0) {
        ssize_t n;

        if (wait_fd (fd, POLLIN, timeout_ms) != 0)
            return -1;
        do {
            n = recv (fd, data, len, 0);
        } while (n < 0 && errno == EINTR);
        if (n <= 0)
            return -1;
        data += n;
        len -= (size_t)n;
    }
    return 0;
}

static void *
echo_server_main (void *argument)
{
    echo_server *server = argument;
    uint8_t buffer[2048];

    while (!server->stop) {
        struct sockaddr_storage client;
        socklen_t client_len = sizeof (client);
        ssize_t n;

        if (wait_fd (server->fd, POLLIN, 100) != 0)
            continue;

        n = recvfrom (server->fd, buffer, sizeof (buffer), 0,
                      (struct sockaddr *)&client, &client_len);
        if (n > 0) {
            /* Hold replies briefly so the relay has processed every queued
             * datagram before the first reply arrives. This makes the
             * same-destination collision test deterministic on fast hosts. */
            struct timespec delay;

            delay.tv_sec = 0;
            delay.tv_nsec = 20 * 1000 * 1000;
            nanosleep (&delay, NULL);

            (void)sendto (server->fd, buffer, (size_t)n, 0,
                          (struct sockaddr *)&client, client_len);
        }
    }

    return NULL;
}

static int
start_echo4 (echo_server *server, struct sockaddr_in *addr)
{
    socklen_t len = sizeof (*addr);
    int fd;

    fd = socket (AF_INET, SOCK_DGRAM, 0);
    if (fd < 0)
        return -1;

    memset (addr, 0, sizeof (*addr));
    TEST_SET_SIN_LEN (addr);
    addr->sin_family = AF_INET;
    addr->sin_addr.s_addr = htonl (INADDR_LOOPBACK);
    addr->sin_port = 0;
    if (bind (fd, (struct sockaddr *)addr, sizeof (*addr)) != 0 ||
        getsockname (fd, (struct sockaddr *)addr, &len) != 0) {
        close (fd);
        return -1;
    }

    server->fd = fd;
    server->stop = 0;
    if (pthread_create (&server->thread, NULL, echo_server_main, server) != 0) {
        close (fd);
        server->fd = -1;
        return -1;
    }
    server->thread_started = 1;
    return 0;
}

static int
start_echo6 (echo_server *server, struct sockaddr_in6 *addr)
{
    socklen_t len = sizeof (*addr);
    int fd;

    fd = socket (AF_INET6, SOCK_DGRAM, 0);
    if (fd < 0)
        return -1;

    memset (addr, 0, sizeof (*addr));
    TEST_SET_SIN6_LEN (addr);
    addr->sin6_family = AF_INET6;
    addr->sin6_addr = in6addr_loopback;
    addr->sin6_port = 0;
    if (bind (fd, (struct sockaddr *)addr, sizeof (*addr)) != 0 ||
        getsockname (fd, (struct sockaddr *)addr, &len) != 0) {
        close (fd);
        return -1;
    }

    server->fd = fd;
    server->stop = 0;
    if (pthread_create (&server->thread, NULL, echo_server_main, server) != 0) {
        close (fd);
        server->fd = -1;
        return -1;
    }
    server->thread_started = 1;
    return 0;
}

static int
find_free_dual_port (void)
{
    struct sockaddr_in addr;
    socklen_t len = sizeof (addr);
    int tcp, udp, port;

    tcp = socket (AF_INET, SOCK_STREAM, 0);
    if (tcp < 0)
        return -1;
    memset (&addr, 0, sizeof (addr));
    TEST_SET_SIN_LEN (&addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl (INADDR_LOOPBACK);
    if (bind (tcp, (struct sockaddr *)&addr, sizeof (addr)) != 0) {
        close (tcp);
        return -1;
    }
    if (getsockname (tcp, (struct sockaddr *)&addr, &len) != 0) {
        close (tcp);
        return -1;
    }
    port = ntohs (addr.sin_port);

    udp = socket (AF_INET, SOCK_DGRAM, 0);
    if (udp < 0) {
        close (tcp);
        return -1;
    }
    if (bind (udp, (struct sockaddr *)&addr, sizeof (addr)) != 0) {
        close (udp);
        close (tcp);
        return -1;
    }

    close (udp);
    close (tcp);
    return port;
}

static int
socks5_handshake (int port)
{
    uint8_t greeting[3] = { 5, 1, 0 };
    uint8_t request[10] = { 5, 3, 0, 1, 0, 0, 0, 0, 0, 0 };
    uint8_t reply[10];
    struct sockaddr_in addr;
    int fd;

    fd = socket (AF_INET, SOCK_STREAM, 0);
    if (fd < 0)
        return -1;

    memset (&addr, 0, sizeof (addr));
    TEST_SET_SIN_LEN (&addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons ((uint16_t)port);
    addr.sin_addr.s_addr = htonl (INADDR_LOOPBACK);

    if (connect (fd, (struct sockaddr *)&addr, sizeof (addr)) != 0) {
        close (fd);
        return -1;
    }

    if (send_all (fd, greeting, sizeof (greeting)) != 0 ||
        recv_exact (fd, reply, 2, 3000) != 0) {
        close (fd);
        return -1;
    }
    if (reply[0] != 5 || reply[1] != 0) {
        close (fd);
        return -1;
    }

    if (send_all (fd, request, sizeof (request)) != 0 ||
        recv_exact (fd, reply, sizeof (reply), 3000) != 0) {
        close (fd);
        return -1;
    }
    if (reply[0] != 5 || reply[1] != 0 || reply[3] != 1 ||
        reply[4] != 127 || reply[5] != 0 || reply[6] != 0 || reply[7] != 1 ||
        reply[8] != (uint8_t)((port >> 8) & 0xff) ||
        reply[9] != (uint8_t)(port & 0xff)) {
        close (fd);
        return -1;
    }

    return fd;
}

/* The relay must answer a domain-addressed control request with REP=8
 * (address type not supported) and close after flushing the reply. */
static int
socks5_domain_rejected (int port)
{
    uint8_t greeting[3] = { 5, 1, 0 };
    uint8_t request[5 + 9 + 2];
    uint8_t reply[10];
    uint8_t extra[16];
    struct sockaddr_in addr;
    ssize_t n;
    int fd;

    fd = socket (AF_INET, SOCK_STREAM, 0);
    if (fd < 0)
        return -1;

    memset (&addr, 0, sizeof (addr));
    TEST_SET_SIN_LEN (&addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons ((uint16_t)port);
    addr.sin_addr.s_addr = htonl (INADDR_LOOPBACK);
    if (connect (fd, (struct sockaddr *)&addr, sizeof (addr)) != 0) {
        close (fd);
        return -1;
    }

    if (send_all (fd, greeting, sizeof (greeting)) != 0 ||
        recv_exact (fd, reply, 2, 3000) != 0 || reply[0] != 5 ||
        reply[1] != 0) {
        close (fd);
        return -1;
    }

    request[0] = 5;
    request[1] = 3;
    request[2] = 0;
    request[3] = 3;
    request[4] = 9;
    memcpy (request + 5, "localhost", 9);
    request[14] = 0;
    request[15] = 80;

    if (send_all (fd, request, sizeof (request)) != 0 ||
        recv_exact (fd, reply, sizeof (reply), 3000) != 0) {
        close (fd);
        return -1;
    }
    if (reply[0] != 5 || reply[1] != 8) {
        close (fd);
        return -1;
    }

    if (wait_fd (fd, POLLIN, 2000) != 0) {
        close (fd);
        return -1;
    }
    do {
        n = recv (fd, extra, sizeof (extra), 0);
    } while (n < 0 && errno == EINTR);
    close (fd);

    /* 0 means the relay closed after the reply. A reset is also acceptable on
     * platforms that turn an unread FIN into ECONNRESET, but no extra bytes
     * may follow the reply. */
    if (n > 0)
        return -1;
    return 0;
}

static int
udp_open (int relay_port, struct sockaddr_in *relay_addr)
{
    int fd = socket (AF_INET, SOCK_DGRAM, 0);

    if (fd < 0)
        return -1;

    memset (relay_addr, 0, sizeof (*relay_addr));
    TEST_SET_SIN_LEN (relay_addr);
    relay_addr->sin_family = AF_INET;
    relay_addr->sin_port = htons ((uint16_t)relay_port);
    relay_addr->sin_addr.s_addr = htonl (INADDR_LOOPBACK);
    return fd;
}

static size_t
build_packet4 (uint8_t *packet, const struct sockaddr_in *dest,
               const void *payload, size_t payload_len)
{
    packet[0] = 0;
    packet[1] = 0;
    packet[2] = 0;
    packet[3] = 1;
    memcpy (packet + 4, &dest->sin_addr, 4);
    memcpy (packet + 8, &dest->sin_port, 2);
    memcpy (packet + 10, payload, payload_len);
    return 10 + payload_len;
}

static size_t
build_packet6 (uint8_t *packet, const struct sockaddr_in6 *dest,
               const void *payload, size_t payload_len)
{
    packet[0] = 0;
    packet[1] = 0;
    packet[2] = 0;
    packet[3] = 4;
    memcpy (packet + 4, &dest->sin6_addr, 16);
    memcpy (packet + 20, &dest->sin6_port, 2);
    memcpy (packet + 22, payload, payload_len);
    return 22 + payload_len;
}

static ssize_t
recv_datagram (int fd, uint8_t *buffer, size_t capacity,
               struct sockaddr_storage *from, int timeout_ms)
{
    socklen_t from_len = sizeof (*from);
    ssize_t n;

    if (wait_fd (fd, POLLIN, timeout_ms) != 0)
        return -1;

    do {
        n = recvfrom (fd, buffer, capacity, 0, (struct sockaddr *)from,
                      &from_len);
    } while (n < 0 && errno == EINTR);
    return n;
}

static int
check_reply4 (const uint8_t *reply, size_t reply_len,
              const struct sockaddr_in *dest, const void *payload,
              size_t payload_len)
{
    if (reply_len != 10 + payload_len)
        return -1;
    if (reply[0] != 0 || reply[1] != 0 || reply[2] != 0 || reply[3] != 1)
        return -1;
    if (memcmp (reply + 4, &dest->sin_addr, 4) != 0)
        return -1;
    if (memcmp (reply + 8, &dest->sin_port, 2) != 0)
        return -1;
    return memcmp (reply + 10, payload, payload_len) == 0 ? 0 : -1;
}

static int
check_reply6 (const uint8_t *reply, size_t reply_len,
              const struct sockaddr_in6 *dest, const void *payload,
              size_t payload_len)
{
    if (reply_len != 22 + payload_len)
        return -1;
    if (reply[0] != 0 || reply[1] != 0 || reply[2] != 0 || reply[3] != 4)
        return -1;
    if (memcmp (reply + 4, &dest->sin6_addr, 16) != 0)
        return -1;
    if (memcmp (reply + 20, &dest->sin6_port, 2) != 0)
        return -1;
    return memcmp (reply + 22, payload, payload_len) == 0 ? 0 : -1;
}

static int
round_trip4 (int udp_fd, const struct sockaddr_in *relay_addr,
             const struct sockaddr_in *dest, const void *payload,
             size_t payload_len, int timeout_ms)
{
    uint8_t packet[2048];
    uint8_t reply[4096];
    struct sockaddr_storage from;
    size_t packet_len;
    ssize_t n;

    if (payload_len > sizeof (packet) - 10)
        return -1;

    packet_len = build_packet4 (packet, dest, payload, payload_len);
    if (sendto (udp_fd, packet, packet_len, 0,
                (const struct sockaddr *)relay_addr,
                sizeof (*relay_addr)) != (ssize_t)packet_len)
        return -1;

    n = recv_datagram (udp_fd, reply, sizeof (reply), &from, timeout_ms);
    if (n < 0)
        return -1;
    return check_reply4 (reply, (size_t)n, dest, payload, payload_len);
}

static int
round_trip6 (int udp_fd, const struct sockaddr_in *relay_addr,
             const struct sockaddr_in6 *dest, const void *payload,
             size_t payload_len, int timeout_ms)
{
    uint8_t packet[2048];
    uint8_t reply[4096];
    struct sockaddr_storage from;
    size_t packet_len;
    ssize_t n;

    if (payload_len > sizeof (packet) - 22)
        return -1;

    packet_len = build_packet6 (packet, dest, payload, payload_len);
    if (sendto (udp_fd, packet, packet_len, 0,
                (const struct sockaddr *)relay_addr,
                sizeof (*relay_addr)) != (ssize_t)packet_len)
        return -1;

    n = recv_datagram (udp_fd, reply, sizeof (reply), &from, timeout_ms);
    if (n < 0)
        return -1;
    return check_reply6 (reply, (size_t)n, dest, payload, payload_len);
}

static int
start_relay (int port, int mode, int repeats, int quic_fake, int quic_padding,
             int pad_min, int pad_max, int game_filter, const char *game_path,
             const char *ipset_path, const char *log_path)
{
    if (zudp_start (port, mode, 64, repeats, quic_fake, quic_padding, pad_min,
                    pad_max, 0, game_filter, NULL, NULL, game_path,
                    ipset_path, log_path) != 0) {
        fprintf (stderr, "zudp_start failed\n");
        return -1;
    }
    if (!zudp_is_running ()) {
        fprintf (stderr, "zudp_is_running is false after start\n");
        zudp_stop ();
        return -1;
    }
    return 0;
}

static int
case_direct (int relay_port, const struct sockaddr_in *echo_addr,
             const char *log_path)
{
    static const char text_a[] = "client-A-same-destination";
    static const char text_b[] = "client-B-same-destination";
    uint8_t malformed[4] = { 5, 1, 0, 0 };
    uint8_t domain[11];
    uint8_t packet[256];
    uint8_t reply[4096];
    struct sockaddr_in relay_addr;
    struct sockaddr_storage from;
    size_t packet_len;
    ssize_t n;
    int ctrl_a = -1;
    int ctrl_b = -1;
    int probe = -1;
    int udp_a = -1;
    int udp_b = -1;
    int res = -1;

    if (start_relay (relay_port, ZUDP_MODE_DIRECT, 6, 0, 0, 1200, 1300, 0,
                     NULL, NULL, log_path) != 0)
        goto out;

    ctrl_a = socks5_handshake (relay_port);
    ctrl_b = socks5_handshake (relay_port);
    if (ctrl_a < 0 || ctrl_b < 0) {
        fprintf (stderr, "SOCKS5 handshake failed\n");
        goto out;
    }

    probe = udp_open (relay_port, &relay_addr);
    if (probe < 0) {
        fprintf (stderr, "could not open probe UDP socket\n");
        goto out;
    }

    if (sendto (probe, malformed, sizeof (malformed), 0,
                (struct sockaddr *)&relay_addr,
                sizeof (relay_addr)) != (ssize_t)sizeof (malformed)) {
        fprintf (stderr, "could not send malformed datagram\n");
        goto out;
    }
    if (wait_fd (probe, POLLIN, 300) == 0) {
        fprintf (stderr, "malformed datagram produced a reply\n");
        goto out;
    }

    domain[0] = 0;
    domain[1] = 0;
    domain[2] = 0;
    domain[3] = 3;
    domain[4] = 3;
    memcpy (domain + 5, "www", 3);
    domain[8] = 0;
    domain[9] = 80;
    domain[10] = 'x';
    if (sendto (probe, domain, sizeof (domain), 0,
                (struct sockaddr *)&relay_addr,
                sizeof (relay_addr)) != (ssize_t)sizeof (domain)) {
        fprintf (stderr, "could not send domain datagram\n");
        goto out;
    }
    if (wait_fd (probe, POLLIN, 300) == 0) {
        fprintf (stderr, "domain UDP datagram produced a reply\n");
        goto out;
    }

    if (zudp_packets_in () != 0 || zudp_packets_out () != 0) {
        fprintf (stderr, "malformed input changed the counters\n");
        goto out;
    }

    /* Both clients send to the same echo destination before either reads.
     * A destination-keyed relay would overwrite client A with client B and
     * send both replies to B. */
    udp_a = udp_open (relay_port, &relay_addr);
    udp_b = udp_open (relay_port, &relay_addr);
    if (udp_a < 0 || udp_b < 0) {
        fprintf (stderr, "could not open client UDP sockets\n");
        goto out;
    }

    packet_len = build_packet4 (packet, echo_addr, text_a, sizeof (text_a));
    if (sendto (udp_a, packet, packet_len, 0,
                (struct sockaddr *)&relay_addr,
                sizeof (relay_addr)) != (ssize_t)packet_len) {
        fprintf (stderr, "client A send failed\n");
        goto out;
    }

    packet_len = build_packet4 (packet, echo_addr, text_b, sizeof (text_b));
    if (sendto (udp_b, packet, packet_len, 0,
                (struct sockaddr *)&relay_addr,
                sizeof (relay_addr)) != (ssize_t)packet_len) {
        fprintf (stderr, "client B send failed\n");
        goto out;
    }

    n = recv_datagram (udp_a, reply, sizeof (reply), &from, 3000);
    if (n < 0 || check_reply4 (reply, (size_t)n, echo_addr, text_a,
                               sizeof (text_a)) != 0) {
        fprintf (stderr,
                 "client A did not get its own reply (same-destination "
                 "collision)\n");
        goto out;
    }

    n = recv_datagram (udp_b, reply, sizeof (reply), &from, 3000);
    if (n < 0 || check_reply4 (reply, (size_t)n, echo_addr, text_b,
                               sizeof (text_b)) != 0) {
        fprintf (stderr, "client B did not get its own reply\n");
        goto out;
    }

    if (zudp_packets_in () != 2 || zudp_packets_out () != 2) {
        fprintf (stderr, "unexpected counters: in=%llu out=%llu\n",
                 (unsigned long long)zudp_packets_in (),
                 (unsigned long long)zudp_packets_out ());
        goto out;
    }

    if (socks5_domain_rejected (relay_port) != 0) {
        fprintf (stderr, "domain control request was not rejected with REP=8\n");
        goto out;
    }

    res = 0;

out:
    if (udp_a >= 0)
        close (udp_a);
    if (udp_b >= 0)
        close (udp_b);
    if (probe >= 0)
        close (probe);
    if (ctrl_a >= 0)
        close (ctrl_a);
    if (ctrl_b >= 0)
        close (ctrl_b);
    zudp_stop ();
    return res;
}

static int
case_ipv6 (int relay_port, const struct sockaddr_in6 *echo_addr,
           const char *log_path)
{
    static const char text[] = "ipv6-echo-payload";
    struct sockaddr_in relay_addr;
    int ctrl = -1;
    int udp_fd = -1;
    int res = -1;

    if (start_relay (relay_port, ZUDP_MODE_DIRECT, 6, 0, 0, 1200, 1300, 0,
                     NULL, NULL, log_path) != 0)
        goto out;

    ctrl = socks5_handshake (relay_port);
    if (ctrl < 0) {
        fprintf (stderr, "IPv6 case: SOCKS5 handshake failed\n");
        goto out;
    }

    udp_fd = udp_open (relay_port, &relay_addr);
    if (udp_fd < 0) {
        fprintf (stderr, "IPv6 case: could not open UDP socket\n");
        goto out;
    }

    if (round_trip6 (udp_fd, &relay_addr, echo_addr, text, sizeof (text),
                     3000) != 0) {
        fprintf (stderr, "IPv6 UDP round trip failed\n");
        goto out;
    }

    if (zudp_packets_in () != 1 || zudp_packets_out () != 1) {
        fprintf (stderr, "IPv6 case: unexpected counters: in=%llu out=%llu\n",
                 (unsigned long long)zudp_packets_in (),
                 (unsigned long long)zudp_packets_out ());
        goto out;
    }

    res = 0;

out:
    if (udp_fd >= 0)
        close (udp_fd);
    if (ctrl >= 0)
        close (ctrl);
    zudp_stop ();
    return res;
}

static int
case_block (int relay_port, const struct sockaddr_in *echo_addr,
            const char *log_path)
{
    static const char blocked_text[] = "blocked-quic";
    static const char allowed_text[] = "allowed-udp";
    struct sockaddr_in relay_addr;
    struct sockaddr_in blocked = *echo_addr;
    uint8_t packet[256];
    size_t packet_len;
    int ctrl = -1;
    int udp_fd = -1;
    int res = -1;

    if (start_relay (relay_port, ZUDP_MODE_BLOCK_QUIC, 6, 0, 0, 1200, 1300,
                     0, NULL, NULL, log_path) != 0)
        goto out;

    ctrl = socks5_handshake (relay_port);
    if (ctrl < 0) {
        fprintf (stderr, "block case: SOCKS5 handshake failed\n");
        goto out;
    }

    udp_fd = udp_open (relay_port, &relay_addr);
    if (udp_fd < 0) {
        fprintf (stderr, "block case: could not open UDP socket\n");
        goto out;
    }

    blocked.sin_port = htons (443);
    packet_len = build_packet4 (packet, &blocked, blocked_text,
                                sizeof (blocked_text));
    if (sendto (udp_fd, packet, packet_len, 0,
                (struct sockaddr *)&relay_addr,
                sizeof (relay_addr)) != (ssize_t)packet_len) {
        fprintf (stderr, "block case: send failed\n");
        goto out;
    }
    if (wait_fd (udp_fd, POLLIN, 300) == 0) {
        fprintf (stderr, "BLOCK_QUIC forwarded UDP/443\n");
        goto out;
    }

    if (round_trip4 (udp_fd, &relay_addr, echo_addr, allowed_text,
                     sizeof (allowed_text), 3000) != 0) {
        fprintf (stderr, "BLOCK_QUIC dropped non-443 UDP\n");
        goto out;
    }

    if (zudp_packets_in () != 2 || zudp_packets_out () != 1) {
        fprintf (stderr, "block case: unexpected counters: in=%llu out=%llu\n",
                 (unsigned long long)zudp_packets_in (),
                 (unsigned long long)zudp_packets_out ());
        goto out;
    }

    res = 0;

out:
    if (udp_fd >= 0)
        close (udp_fd);
    if (ctrl >= 0)
        close (ctrl);
    zudp_stop ();
    return res;
}

static int
write_file (const char *path, const void *data, size_t len)
{
    FILE *fp = fopen (path, "wb");

    if (!fp)
        return -1;
    if (len > 0 && fwrite (data, 1, len, fp) != len) {
        fclose (fp);
        return -1;
    }
    fclose (fp);
    return 0;
}

static int
case_fake (int relay_port, const struct sockaddr_in *echo_addr,
           const char *log_path)
{
    static const char ipset_text[] = "127.0.0.1/32\n";
    static const uint8_t fake_blob[] = TEST_FAKE_TEXT;
    char game_path[256];
    char ipset_path[256];
    struct sockaddr_in relay_addr;
    uint8_t packet[256];
    uint8_t reply[4096];
    struct sockaddr_storage from;
    char real_texts[TEST_FAKE_TEXTS][64];
    int real_count = 0;
    int fake_count = 0;
    int quiet = 0;
    int ctrl = -1;
    int udp_fd = -1;
    int res = -1;
    int i;
    int tries;

    snprintf (game_path, sizeof (game_path), "/tmp/zapret-udp-game-%ld.bin",
              (long)getpid ());
    snprintf (ipset_path, sizeof (ipset_path),
              "/tmp/zapret-udp-game-ipset-%ld.txt", (long)getpid ());
    unlink (game_path);
    unlink (ipset_path);

    if (write_file (game_path, fake_blob, sizeof (fake_blob)) != 0 ||
        write_file (ipset_path, ipset_text, sizeof (ipset_text) - 1) != 0) {
        fprintf (stderr, "fake case: could not write fake inputs\n");
        goto out;
    }

    if (start_relay (relay_port, ZUDP_MODE_FAKE, TEST_FAKE_REPEATS, 0, 0,
                     1200, 1300, 1, game_path, ipset_path, log_path) != 0)
        goto out;

    ctrl = socks5_handshake (relay_port);
    if (ctrl < 0) {
        fprintf (stderr, "fake case: SOCKS5 handshake failed\n");
        goto out;
    }

    udp_fd = udp_open (relay_port, &relay_addr);
    if (udp_fd < 0) {
        fprintf (stderr, "fake case: could not open UDP socket\n");
        goto out;
    }

    for (i = 0; i < TEST_FAKE_TEXTS; i++) {
        size_t packet_len;

        snprintf (real_texts[i], sizeof (real_texts[i]), "fake-real-%d", i);
        packet_len = build_packet4 (packet, echo_addr, real_texts[i],
                                    strlen (real_texts[i]) + 1);
        if (sendto (udp_fd, packet, packet_len, 0,
                    (struct sockaddr *)&relay_addr,
                    sizeof (relay_addr)) != (ssize_t)packet_len) {
            fprintf (stderr, "fake case: send %d failed\n", i);
            goto out;
        }
    }

    /* The first three datagrams of the client each produce TEST_FAKE_REPEATS
     * fake copies; datagrams four and five must not. Wait
     * for a quiet period after the fifth real reply so a budget regression
     * that keeps sending fakes is fully observed, not cut off early. */
    for (tries = 0; tries < 40; tries++) {
        ssize_t n;

        n = recv_datagram (udp_fd, reply, sizeof (reply), &from, 100);
        if (n < 0) {
            if (real_count == TEST_FAKE_TEXTS && ++quiet >= 3)
                break;
            continue;
        }
        quiet = 0;

        if (n == 10 + (ssize_t)sizeof (fake_blob) &&
            memcmp (reply + 10, fake_blob, sizeof (fake_blob)) == 0) {
            fake_count++;
        } else {
            int matched = 0;

            for (i = 0; i < TEST_FAKE_TEXTS; i++) {
                size_t len = strlen (real_texts[i]) + 1;

                if (check_reply4 (reply, (size_t)n, echo_addr, real_texts[i],
                                  len) == 0) {
                    real_count++;
                    matched = 1;
                    break;
                }
            }
            if (!matched) {
                fprintf (stderr, "fake case: unexpected reply\n");
                goto out;
            }
        }
    }

    if (real_count != TEST_FAKE_TEXTS) {
        fprintf (stderr, "fake case: got %d/%d real replies\n", real_count,
                 TEST_FAKE_TEXTS);
        goto out;
    }
    if (fake_count != TEST_FAKE_REPEATS * TEST_FAKE_BUDGET) {
        fprintf (stderr, "fake case: fake count %d, expected %d\n",
                 fake_count, TEST_FAKE_REPEATS * TEST_FAKE_BUDGET);
        goto out;
    }
    if (zudp_packets_in () != TEST_FAKE_TEXTS ||
        zudp_packets_out () != (uint64_t)(real_count + fake_count)) {
        fprintf (stderr, "fake case: unexpected counters: in=%llu out=%llu\n",
                 (unsigned long long)zudp_packets_in (),
                 (unsigned long long)zudp_packets_out ());
        goto out;
    }

    res = 0;

out:
    if (udp_fd >= 0)
        close (udp_fd);
    if (ctrl >= 0)
        close (ctrl);
    zudp_stop ();
    unlink (game_path);
    unlink (ipset_path);
    return res;
}

static int
case_restart (int relay_port, const struct sockaddr_in *echo_addr,
              const char *log_path)
{
    struct sockaddr_in relay_addr;
    int ctrl;
    int udp_fd;
    int round;

    for (round = 0; round < 2; round++) {
        if (start_relay (relay_port, ZUDP_MODE_DIRECT, 6, 0, 0, 1200, 1300, 0,
                         NULL, NULL, log_path) != 0)
            return -1;

        ctrl = socks5_handshake (relay_port);
        if (ctrl < 0) {
            fprintf (stderr, "restart case: SOCKS5 handshake %d failed\n",
                     round);
            zudp_stop ();
            return -1;
        }

        udp_fd = udp_open (relay_port, &relay_addr);
        if (udp_fd < 0 ||
            round_trip4 (udp_fd, &relay_addr, echo_addr, "restart", 8,
                         3000) != 0 ||
            zudp_packets_in () != 1 || zudp_packets_out () != 1) {
            fprintf (stderr, "restart case: round trip %d failed\n", round);
            if (udp_fd >= 0)
                close (udp_fd);
            close (ctrl);
            zudp_stop ();
            return -1;
        }

        close (udp_fd);
        close (ctrl);
        zudp_stop ();
        if (zudp_is_running ()) {
            fprintf (stderr, "zudp_is_running is true after stop\n");
            return -1;
        }
    }

    return 0;
}

static void
stop_echo (echo_server *server)
{
    if (!server->thread_started)
        return;
    server->stop = 1;
    pthread_join (server->thread, NULL);
    close (server->fd);
    server->fd = -1;
    server->thread_started = 0;
}

int
main (void)
{
    echo_server echo4;
    echo_server echo6;
    struct sockaddr_in echo4_addr;
    struct sockaddr_in6 echo6_addr;
    char log_path[256] = { 0 };
    int relay_port;
    int have6;
    int res = 1;

    /* A control request may race a relay-side close. Do not let that kill the
     * test process on platforms that deliver SIGPIPE. */
    signal (SIGPIPE, SIG_IGN);

    memset (&echo4, 0, sizeof (echo4));
    memset (&echo6, 0, sizeof (echo6));
    echo4.fd = -1;
    echo6.fd = -1;

    if (start_echo4 (&echo4, &echo4_addr) != 0) {
        perror ("start IPv4 echo");
        return 1;
    }

    have6 = start_echo6 (&echo6, &echo6_addr) == 0;
    if (!have6)
        printf ("SKIP: IPv6 loopback is unavailable\n");

    relay_port = find_free_dual_port ();
    if (relay_port < 0) {
        fprintf (stderr, "could not find a free relay port\n");
        goto out;
    }

    snprintf (log_path, sizeof (log_path), "/tmp/zapret-udp-relay-check-%ld.log",
              (long)getpid ());
    unlink (log_path);

    if (case_direct (relay_port, &echo4_addr, log_path) != 0) {
        fprintf (stderr, "FAIL: direct mode\n");
        goto out;
    }
    printf ("PASS: direct mode, two clients on one destination\n");

    if (have6) {
        if (case_ipv6 (relay_port, &echo6_addr, log_path) != 0) {
            fprintf (stderr, "FAIL: IPv6 round trip\n");
            goto out;
        }
        printf ("PASS: IPv6 destination round trip\n");
    }

    if (case_block (relay_port, &echo4_addr, log_path) != 0) {
        fprintf (stderr, "FAIL: BLOCK_QUIC\n");
        goto out;
    }
    printf ("PASS: BLOCK_QUIC\n");

    if (case_fake (relay_port, &echo4_addr, log_path) != 0) {
        fprintf (stderr, "FAIL: FAKE mode smoke test\n");
        goto out;
    }
    printf ("PASS: FAKE mode fake budget\n");

    if (case_restart (relay_port, &echo4_addr, log_path) != 0) {
        fprintf (stderr, "FAIL: start/stop/restart\n");
        goto out;
    }
    printf ("PASS: start/stop/restart and counters\n");

    res = 0;

out:
    zudp_stop ();
    stop_echo (&echo4);
    stop_echo (&echo6);
    unlink (log_path);
    if (res == 0)
        printf ("PASS\n");
    else
        printf ("FAIL\n");
    return res;
}
