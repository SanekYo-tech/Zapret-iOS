/*
 * ZapretUDPRelay
 * --------------
 * A single-threaded SOCKS5 UDP ASSOCIATE server for hev-socks5-tunnel.
 * See UDPRelay.h for the contract. The event loop never allocates per packet:
 * all buffers live in one heap-allocated state.
 *
 * Flows are keyed by the hev-side UDP source address/port (the socket that
 * sends SOCKS5 datagrams to 127.0.0.1:10809), not by destination. hev keeps
 * one UDP socket per (app source, destination), so a client entry here maps
 * one-to-one to a hev flow. Each client owns its outbound IPv4 socket and,
 * lazily, an outbound IPv6 socket. Replies are read from the socket that
 * actually sent the query and wrapped with the real remote source, then sent
 * back to that client. Two apps talking to the same server therefore no
 * longer overwrite each other, and asymmetric replies work.
 */

#include "UDPRelay.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#define ZUDP_MAX_DATAGRAM 65536
#define ZUDP_MAX_UDP_PAYLOAD 65507
#define ZUDP_BLOB_MAX 4096
#define ZUDP_IPSET_MAX_FILE (50u * 1024u * 1024u)
#define ZUDP_IPSET_MAX_RANGES 300000

/* hev keeps one control connection per UDP flow. Keep a hard cap of 64; each
 * control is small, but the relay also owns up to two sockets per UDP client,
 * so fd use has to stay predictable on iOS. */
#define ZUDP_MAX_CONTROLS 64
#define ZUDP_CTRL_IN 512
#define ZUDP_CTRL_OUT 64

/* One entry per hev UDP source address/port. 64 clients use at most 128
 * outbound sockets plus 64 controls, the listener, the hev-facing UDP socket
 * and the wake pipe. */
#define ZUDP_MAX_CLIENTS 64

#define ZUDP_CTRL_HANDSHAKE_TIMEOUT_MS 5000
#define ZUDP_CTRL_READY_TIMEOUT_MS 60000
#define ZUDP_CTRL_EVICT_IDLE_MS 1000
#define ZUDP_CLIENT_IDLE_MS 60000
#define ZUDP_CLIENT_EVICT_IDLE_MS 5000
#define ZUDP_ACCEPT_BACKOFF_MS 500

/* Flowseal's n3 cutoff: only the first three datagrams of a flow may carry
 * fakes or padding. */
#define ZUDP_FAKE_BUDGET 3
#define ZUDP_PADDING_BUDGET 3

#define ZUDP_OUT_SOCKET_BUFFER (256 * 1024)
#define ZUDP_POLL_TIMEOUT_MS 1000

/* Fixed fds first, then the control table, then two outbound sockets per
 * client. The poll array is sized once for the worst case:
 *   3 + 64 + 64 * 2 = 195 entries. */
#define ZUDP_POLL_LISTEN 0
#define ZUDP_POLL_UDP 1
#define ZUDP_POLL_WAKE 2
#define ZUDP_POLL_CTRL_BASE 3
#define ZUDP_POLL_CLIENT_BASE (ZUDP_POLL_CTRL_BASE + ZUDP_MAX_CONTROLS)
#define ZUDP_POLL_COUNT (ZUDP_POLL_CLIENT_BASE + ZUDP_MAX_CLIENTS * 2)

#define ZUDP_LOG_INTERVAL_MS 5000
#define ZUDP_READ_BATCH 64

#ifdef MSG_NOSIGNAL
#define ZUDP_SEND_FLAGS MSG_NOSIGNAL
#else
#define ZUDP_SEND_FLAGS 0
#endif

#ifdef __APPLE__
#define ZUDP_SET_SIN_LEN(sin) ((sin)->sin_len = (uint8_t)sizeof (*(sin)))
#define ZUDP_SET_SIN6_LEN(sin6) ((sin6)->sin6_len = (uint8_t)sizeof (*(sin6)))
#else
#define ZUDP_SET_SIN_LEN(sin) ((void)(sin))
#define ZUDP_SET_SIN6_LEN(sin6) ((void)(sin6))
#endif

enum {
    ZUDP_CTRL_GREETING = 0,
    ZUDP_CTRL_REQUEST = 1,
    ZUDP_CTRL_READY = 2
};

typedef struct {
    int family;
    uint8_t addr[16];
    uint16_t port;
} zudp_dest;

/* A hev-side UDP flow. The outbound sockets below are what receive replies,
 * so their identity (rather than the reply's remote address) selects the
 * destination client. */
typedef struct {
    int used;
    uint64_t last_used_ms;
    uint64_t created_ms;
    struct sockaddr_storage client;
    socklen_t client_len;
    int out4_fd;
    int out6_fd;
    int fake_budget;
    int padding_budget;
} zudp_client;

typedef struct {
    uint32_t start;
    uint32_t end;
} zudp_range;

typedef struct {
    zudp_range *ranges;
    size_t count;
} zudp_ipset;

typedef struct {
    int fd;
    int state;
    int close_after_flush;
    uint64_t last_activity_ms;
    size_t in_len;
    size_t out_len;
    size_t out_off;
    uint8_t in[ZUDP_CTRL_IN];
    uint8_t out[ZUDP_CTRL_OUT];
} zudp_ctrl;

typedef struct {
    int listen_fd;
    int udp_fd;
    int wake_r;
    int wake_w;
    int log_fd;

    int port;
    int mode;
    int ttl;
    int repeats;
    int quic_fake;
    int quic_padding;
    int pad_min;
    int pad_max;
    int discord_voice;
    int game_filter;

    uint8_t quic_blob[ZUDP_BLOB_MAX];
    size_t quic_len;
    uint8_t discord_blob[ZUDP_BLOB_MAX];
    size_t discord_len;
    uint8_t game_blob[ZUDP_BLOB_MAX];
    size_t game_len;
    zudp_ipset ipset;

    zudp_ctrl controls[ZUDP_MAX_CONTROLS];
    zudp_client clients[ZUDP_MAX_CLIENTS];

    uint8_t rx[ZUDP_MAX_DATAGRAM];
    uint8_t tx[ZUDP_MAX_DATAGRAM + 32];

    /* Seeded once; used only for QUIC padding lengths. */
    uint64_t rng;
    uint64_t accept_backoff_until_ms;

    int running;
    int stop;
    uint64_t packets_in;
    uint64_t packets_out;
    uint64_t last_control_log_ms;
    uint64_t last_packet_log_ms;
} zudp_state;

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_lifecycle = PTHREAD_MUTEX_INITIALIZER;
static pthread_t g_thread;
static zudp_state *g_state;

static uint64_t
zudp_now_ms (void)
{
    struct timespec ts;

    if (clock_gettime (CLOCK_MONOTONIC, &ts) != 0)
        return (uint64_t)time (NULL) * 1000u;

    return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
}

static void
zudp_write_all (int fd, const char *data, size_t len)
{
    while (len > 0) {
        ssize_t n = write (fd, data, len);
        if (n > 0) {
            data += n;
            len -= (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            break;
        }
    }
}

static void
zudp_log (zudp_state *state, const char *fmt, ...)
{
    char line[1024];
    char stamp[40];
    time_t now;
    struct tm tm;
    va_list ap;
    int prefix;
    size_t len;

    if (!state || state->log_fd < 0)
        return;

    now = time (NULL);
    if (localtime_r (&now, &tm))
        strftime (stamp, sizeof (stamp), "%Y-%m-%d %H:%M:%S", &tm);
    else
        stamp[0] = '\0';

    prefix = snprintf (line, sizeof (line), "[%s] ", stamp);
    if (prefix < 0 || (size_t)prefix >= sizeof (line))
        return;

    va_start (ap, fmt);
    vsnprintf (line + prefix, sizeof (line) - (size_t)prefix, fmt, ap);
    va_end (ap);

    len = strlen (line);
    if (len < sizeof (line) - 1)
        line[len++] = '\n';
    zudp_write_all (state->log_fd, line, len);
}

static void
zudp_log_throttled (zudp_state *state, uint64_t *last, const char *message)
{
    uint64_t now = zudp_now_ms ();

    if (*last != 0 && now - *last < ZUDP_LOG_INTERVAL_MS)
        return;
    *last = now;
    zudp_log (state, "%s", message);
}

static const char *
zudp_mode_name (int mode)
{
    switch (mode) {
    case ZUDP_MODE_OFF:
        return "off";
    case ZUDP_MODE_DIRECT:
        return "direct";
    case ZUDP_MODE_FAKE:
        return "fake";
    case ZUDP_MODE_BLOCK_QUIC:
        return "block-quic";
    default:
        return "unknown";
    }
}

static int
zudp_set_nonblock (int fd)
{
    int flags = fcntl (fd, F_GETFL, 0);
    if (flags < 0)
        return -1;
    return fcntl (fd, F_SETFL, flags | O_NONBLOCK);
}

static void
zudp_set_nosigpipe (int fd)
{
#ifdef SO_NOSIGPIPE
    int one = 1;
    (void)setsockopt (fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof (one));
#else
    (void)fd;
#endif
}

static int
zudp_sockaddr_from_dest (const zudp_dest *dest, struct sockaddr_storage *ss,
                         socklen_t *slen)
{
    memset (ss, 0, sizeof (*ss));

    if (dest->family == AF_INET) {
        struct sockaddr_in *sin = (struct sockaddr_in *)ss;
        ZUDP_SET_SIN_LEN (sin);
        sin->sin_family = AF_INET;
        sin->sin_port = htons (dest->port);
        memcpy (&sin->sin_addr, dest->addr, 4);
        *slen = sizeof (*sin);
        return 0;
    }

    if (dest->family == AF_INET6) {
        struct sockaddr_in6 *sin6 = (struct sockaddr_in6 *)ss;
        ZUDP_SET_SIN6_LEN (sin6);
        sin6->sin6_family = AF_INET6;
        sin6->sin6_port = htons (dest->port);
        memcpy (&sin6->sin6_addr, dest->addr, 16);
        *slen = sizeof (*sin6);
        return 0;
    }

    return -1;
}

/* Small local LCG, seeded once at start. Padding lengths do not need
 * cryptographic randomness, only variation per datagram. */
static uint32_t
zudp_random (zudp_state *state)
{
    state->rng = state->rng * 6364136223846793005ull + 1442695040888963407ull;
    return (uint32_t)(state->rng >> 33);
}

static size_t
zudp_random_range (zudp_state *state, size_t low, size_t high)
{
    uint64_t span;

    if (high <= low)
        return low;
    span = (uint64_t)(high - low) + 1;
    return low + (size_t)((uint64_t)zudp_random (state) % span);
}

static int
zudp_sockaddr_equal (const struct sockaddr_storage *a, socklen_t a_len,
                     const struct sockaddr_storage *b, socklen_t b_len)
{
    const struct sockaddr *sa = (const struct sockaddr *)a;
    const struct sockaddr *sb = (const struct sockaddr *)b;

    if (sa->sa_family != sb->sa_family)
        return 0;

    if (sa->sa_family == AF_INET) {
        const struct sockaddr_in *ia = (const struct sockaddr_in *)a;
        const struct sockaddr_in *ib = (const struct sockaddr_in *)b;

        if (a_len < sizeof (*ia) || b_len < sizeof (*ib))
            return 0;
        return ia->sin_port == ib->sin_port &&
               memcmp (&ia->sin_addr, &ib->sin_addr,
                       sizeof (ia->sin_addr)) == 0;
    }

    if (sa->sa_family == AF_INET6) {
        const struct sockaddr_in6 *ia = (const struct sockaddr_in6 *)a;
        const struct sockaddr_in6 *ib = (const struct sockaddr_in6 *)b;

        if (a_len < sizeof (*ia) || b_len < sizeof (*ib))
            return 0;
        return ia->sin6_port == ib->sin6_port &&
               memcmp (&ia->sin6_addr, &ib->sin6_addr,
                       sizeof (ia->sin6_addr)) == 0;
    }

    return 0;
}

static void
zudp_tune_out_socket (int fd)
{
    int size = ZUDP_OUT_SOCKET_BUFFER;

    /* A burst of replies should not be dropped just because hev is briefly
     * slow to drain. iOS may clamp these values; failures are harmless. */
    (void)setsockopt (fd, SOL_SOCKET, SO_SNDBUF, &size, sizeof (size));
    (void)setsockopt (fd, SOL_SOCKET, SO_RCVBUF, &size, sizeof (size));
}

static int
zudp_open_out4 (void)
{
    struct sockaddr_in addr;
    int fd = socket (AF_INET, SOCK_DGRAM, 0);

    if (fd < 0)
        return -1;

    zudp_set_nosigpipe (fd);
    zudp_tune_out_socket (fd);
    if (zudp_set_nonblock (fd) != 0) {
        close (fd);
        return -1;
    }

    memset (&addr, 0, sizeof (addr));
    ZUDP_SET_SIN_LEN (&addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl (INADDR_ANY);
    addr.sin_port = 0;
    if (bind (fd, (struct sockaddr *)&addr, sizeof (addr)) != 0) {
        close (fd);
        return -1;
    }

    return fd;
}

static int
zudp_open_out6 (void)
{
    struct sockaddr_in6 addr;
    int v6only = 1;
    int fd = socket (AF_INET6, SOCK_DGRAM, 0);

    if (fd < 0)
        return -1;

    zudp_set_nosigpipe (fd);
    zudp_tune_out_socket (fd);
    (void)setsockopt (fd, IPPROTO_IPV6, IPV6_V6ONLY, &v6only, sizeof (v6only));
    if (zudp_set_nonblock (fd) != 0) {
        close (fd);
        return -1;
    }

    memset (&addr, 0, sizeof (addr));
    ZUDP_SET_SIN6_LEN (&addr);
    addr.sin6_family = AF_INET6;
    addr.sin6_addr = in6addr_any;
    addr.sin6_port = 0;
    if (bind (fd, (struct sockaddr *)&addr, sizeof (addr)) != 0) {
        close (fd);
        return -1;
    }

    return fd;
}

static void
zudp_client_close (zudp_state *state, zudp_client *client)
{
    (void)state;

    if (client->out4_fd >= 0)
        close (client->out4_fd);
    if (client->out6_fd >= 0)
        close (client->out6_fd);

    memset (client, 0, sizeof (*client));
    client->out4_fd = -1;
    client->out6_fd = -1;
}

static zudp_client *
zudp_client_find (zudp_state *state, const struct sockaddr_storage *from,
                  socklen_t from_len, uint64_t now)
{
    int i;

    for (i = 0; i < ZUDP_MAX_CLIENTS; i++) {
        zudp_client *client = &state->clients[i];

        if (!client->used)
            continue;
        if (!zudp_sockaddr_equal (&client->client, client->client_len, from,
                                  from_len))
            continue;

        client->last_used_ms = now;
        return client;
    }

    return NULL;
}

static zudp_client *
zudp_client_create (zudp_state *state, const struct sockaddr_storage *from,
                    socklen_t from_len, uint64_t now)
{
    zudp_client *slot = NULL;
    zudp_client *oldest = NULL;
    int fd;
    int i;

    if (from_len > sizeof (state->clients[0].client))
        from_len = (socklen_t)sizeof (state->clients[0].client);

    for (i = 0; i < ZUDP_MAX_CLIENTS; i++) {
        zudp_client *client = &state->clients[i];

        if (!client->used) {
            if (!slot)
                slot = client;
            continue;
        }
        if (!oldest || client->last_used_ms < oldest->last_used_ms)
            oldest = client;
    }

    if (!slot) {
        /* Never overwrite an active client: only an entry that has already
         * been idle for a few seconds is safe to recycle. */
        if (oldest &&
            now - oldest->last_used_ms >= ZUDP_CLIENT_EVICT_IDLE_MS) {
            zudp_log_throttled (state, &state->last_packet_log_ms,
                                "client: evicting an idle flow for a new one");
            zudp_client_close (state, oldest);
            slot = oldest;
        } else {
            zudp_log_throttled (state, &state->last_packet_log_ms,
                                "client: table is full of active flows; "
                                "dropping a datagram");
            return NULL;
        }
    }

    fd = zudp_open_out4 ();
    if (fd < 0) {
        zudp_log_throttled (state, &state->last_packet_log_ms,
                            "client: could not open an IPv4 outbound socket");
        return NULL;
    }

    memset (slot, 0, sizeof (*slot));
    slot->used = 1;
    slot->last_used_ms = now;
    slot->created_ms = now;
    memcpy (&slot->client, from, (size_t)from_len);
    slot->client_len = from_len;
    slot->out4_fd = fd;
    slot->out6_fd = -1;
    slot->fake_budget = ZUDP_FAKE_BUDGET;
    slot->padding_budget = ZUDP_PADDING_BUDGET;
    return slot;
}

static int
zudp_client_out6 (zudp_state *state, zudp_client *client)
{
    if (client->out6_fd >= 0)
        return client->out6_fd;

    client->out6_fd = zudp_open_out6 ();
    if (client->out6_fd < 0)
        zudp_log_throttled (state, &state->last_packet_log_ms,
                            "client: IPv6 outbound socket unavailable");
    return client->out6_fd;
}

static void
zudp_expire_clients (zudp_state *state, uint64_t now)
{
    int expired = 0;
    int i;

    for (i = 0; i < ZUDP_MAX_CLIENTS; i++) {
        zudp_client *client = &state->clients[i];

        if (!client->used)
            continue;
        if (now - client->last_used_ms < ZUDP_CLIENT_IDLE_MS)
            continue;

        zudp_client_close (state, client);
        expired++;
    }

    if (expired > 0)
        zudp_log_throttled (state, &state->last_packet_log_ms,
                            "client: expired idle flows");
}

static int
zudp_ipset_contains (const zudp_ipset *set, uint32_t ip)
{
    size_t lo = 0, hi = set->count;

    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (ip < set->ranges[mid].start)
            hi = mid;
        else if (ip > set->ranges[mid].end)
            lo = mid + 1;
        else
            return 1;
    }

    return 0;
}

static int
zudp_range_compare (const void *a, const void *b)
{
    const zudp_range *ra = a;
    const zudp_range *rb = b;

    if (ra->start < rb->start)
        return -1;
    if (ra->start > rb->start)
        return 1;
    if (ra->end < rb->end)
        return -1;
    if (ra->end > rb->end)
        return 1;
    return 0;
}

static void
zudp_ipset_free (zudp_ipset *set)
{
    free (set->ranges);
    set->ranges = NULL;
    set->count = 0;
}

static size_t
zudp_load_blob (zudp_state *state, const char *path, uint8_t *buffer,
                const char *label)
{
    FILE *fp;
    size_t len;

    if (!path || !path[0]) {
        zudp_log (state, "%s fake: disabled", label);
        return 0;
    }

    fp = fopen (path, "rb");
    if (!fp) {
        zudp_log (state, "%s fake: cannot open %s (%s)", label, path,
                  strerror (errno));
        return 0;
    }

    len = fread (buffer, 1, ZUDP_BLOB_MAX, fp);
    if (ferror (fp))
        len = 0;
    fclose (fp);

    if (len == 0)
        zudp_log (state, "%s fake: %s is empty", label, path);
    else
        zudp_log (state, "%s fake: %zu bytes from %s", label, len, path);

    return len;
}

static int
zudp_parse_range (char *text, zudp_range *range)
{
    char *slash;
    char *endptr;
    long prefix = 32;
    struct in_addr addr;
    uint32_t ip, mask;

    slash = strchr (text, '/');
    if (slash) {
        *slash = '\0';
        errno = 0;
        prefix = strtol (slash + 1, &endptr, 10);
        if (errno != 0 || endptr == slash + 1 || *endptr != '\0')
            return -1;
        if (prefix < 0 || prefix > 32)
            return -1;
    }

    if (inet_pton (AF_INET, text, &addr) != 1)
        return -1;

    ip = ntohl (addr.s_addr);
    if (prefix == 0)
        mask = 0;
    else
        mask = 0xffffffffu << (32 - (unsigned int)prefix);

    range->start = ip & mask;
    range->end = range->start | ~mask;
    return 0;
}

static void
zudp_load_ipset (zudp_state *state, const char *path)
{
    struct stat st;
    FILE *fp;
    char line[256];
    size_t capacity = 0;
    size_t ignored = 0;
    int truncated = 0;

    if (!path || !path[0]) {
        zudp_log (state, "ipset: disabled");
        return;
    }

    if (stat (path, &st) != 0) {
        zudp_log (state, "ipset: cannot stat %s (%s)", path, strerror (errno));
        return;
    }
    if (st.st_size > (off_t)ZUDP_IPSET_MAX_FILE) {
        zudp_log (state, "ipset: %s is too large (%lld bytes), ignored",
                  path, (long long)st.st_size);
        return;
    }

    fp = fopen (path, "r");
    if (!fp) {
        zudp_log (state, "ipset: cannot open %s (%s)", path, strerror (errno));
        return;
    }

    while (fgets (line, sizeof (line), fp)) {
        char *text = line;
        char *comment;
        zudp_range range;

        if (!strchr (line, '\n') && !feof (fp)) {
            int ch;
            while ((ch = fgetc (fp)) != '\n' && ch != EOF)
                ;
            ignored++;
            continue;
        }

        while (*text == ' ' || *text == '\t')
            text++;
        comment = strpbrk (text, "#;");
        if (comment)
            *comment = '\0';

        text[strcspn (text, "\r\n")] = '\0';
        {
            size_t len = strlen (text);
            while (len > 0 && (text[len - 1] == ' ' || text[len - 1] == '\t'))
                text[--len] = '\0';
        }

        if (!text[0])
            continue;

        if (state->ipset.count >= ZUDP_IPSET_MAX_RANGES) {
            truncated = 1;
            break;
        }

        if (zudp_parse_range (text, &range) != 0) {
            ignored++;
            continue;
        }

        if (state->ipset.count == capacity) {
            size_t next = capacity ? capacity * 2 : 4096;
            zudp_range *ranges;

            if (next > ZUDP_IPSET_MAX_RANGES)
                next = ZUDP_IPSET_MAX_RANGES;
            ranges = realloc (state->ipset.ranges, next * sizeof (*ranges));
            if (!ranges) {
                zudp_log (state, "ipset: out of memory at %zu entries",
                          state->ipset.count);
                break;
            }
            state->ipset.ranges = ranges;
            capacity = next;
        }

        state->ipset.ranges[state->ipset.count++] = range;
    }

    fclose (fp);

    if (state->ipset.count == 0) {
        zudp_log (state, "ipset: no IPv4 entries in %s (%zu ignored)", path,
                  ignored);
        zudp_ipset_free (&state->ipset);
        return;
    }

    qsort (state->ipset.ranges, state->ipset.count, sizeof (zudp_range),
           zudp_range_compare);

    {
        size_t write = 0;
        size_t i;

        for (i = 1; i < state->ipset.count; i++) {
            zudp_range *current = &state->ipset.ranges[write];
            zudp_range *next = &state->ipset.ranges[i];

            if (current->end == 0xffffffffu ||
                next->start <= current->end + 1) {
                if (next->end > current->end)
                    current->end = next->end;
            } else {
                state->ipset.ranges[++write] = *next;
            }
        }
        state->ipset.count = write + 1;
    }

    zudp_log (state, "ipset: %zu ranges from %s (%zu ignored%s)",
              state->ipset.count, path, ignored,
              truncated ? ", truncated" : "");
}

/* Returns 1 if at least one fake copy left the socket. The caller uses that
 * to charge the per-client fake budget once per real datagram, not once per
 * copy. */
static int
zudp_send_fake (zudp_state *state, int fd, const zudp_dest *dest,
                const uint8_t *blob, size_t len, int copies)
{
    struct sockaddr_storage ss;
    socklen_t slen;
    socklen_t optlen;
    int level;
    int option;
    int ttl;
    int original = 0;
    int sent = 0;
    int i;

    if (fd < 0 || len == 0 || copies <= 0)
        return 0;
    if (zudp_sockaddr_from_dest (dest, &ss, &slen) != 0)
        return 0;

    if (dest->family == AF_INET) {
        level = IPPROTO_IP;
        option = IP_TTL;
    } else {
        level = IPPROTO_IPV6;
        option = IPV6_UNICAST_HOPS;
    }

    /* Read the per-client socket's current TTL instead of assuming 64, so
     * restoring after the fake copies cannot change real datagrams. */
    optlen = sizeof (original);
    if (getsockopt (fd, level, option, &original, &optlen) != 0) {
        zudp_log_throttled (state, &state->last_packet_log_ms,
                            "fake: could not read the socket TTL");
        return 0;
    }

    ttl = state->ttl;
    if (setsockopt (fd, level, option, &ttl, sizeof (ttl)) != 0) {
        zudp_log_throttled (state, &state->last_packet_log_ms,
                            "fake: could not set the fake TTL");
        return 0;
    }

    for (i = 0; i < copies; i++) {
        ssize_t n;
        do {
            n = sendto (fd, blob, len, 0, (struct sockaddr *)&ss, slen);
        } while (n < 0 && errno == EINTR);
        if (n >= 0) {
            sent = 1;
        } else if (errno != EAGAIN && errno != EWOULDBLOCK) {
            break;
        }
    }

    /* Fake failures must never affect the real datagram. */
    if (setsockopt (fd, level, option, &original, sizeof (original)) != 0)
        zudp_log_throttled (state, &state->last_packet_log_ms,
                            "fake: could not restore the socket TTL");

    return sent;
}

static int
zudp_is_discord_port (uint16_t port)
{
    return (port >= 19294 && port <= 19344) ||
           (port >= 50000 && port <= 50100);
}

static void
zudp_send_fakes (zudp_state *state, zudp_client *client, int fd,
                 const zudp_dest *dest)
{
    int sent = 0;

    /* Flowseal's n3 cutoff: after three fake-bearing datagrams the flow stops
     * getting fakes, which avoids 6x/20x amplification on every packet. */
    if (client->fake_budget <= 0)
        return;

    if (dest->port == 443 && state->quic_fake && state->quic_len)
        sent |= zudp_send_fake (state, fd, dest, state->quic_blob,
                                state->quic_len, state->repeats);

    if (state->discord_voice && state->discord_len &&
        zudp_is_discord_port (dest->port))
        sent |= zudp_send_fake (state, fd, dest, state->discord_blob,
                                state->discord_len, state->repeats);

    if (state->game_filter && state->game_len &&
        dest->family == AF_INET) {
        uint32_t ip;
        memcpy (&ip, dest->addr, 4);
        if (zudp_ipset_contains (&state->ipset, ntohl (ip)))
            sent |= zudp_send_fake (state, fd, dest, state->game_blob,
                                    state->game_len, state->repeats);
    }

    if (sent)
        client->fake_budget--;
}

static void
zudp_count_in (zudp_state *state)
{
    pthread_mutex_lock (&g_lock);
    state->packets_in++;
    pthread_mutex_unlock (&g_lock);
}

static void
zudp_count_out (zudp_state *state)
{
    pthread_mutex_lock (&g_lock);
    state->packets_out++;
    pthread_mutex_unlock (&g_lock);
}

static int
zudp_parse_datagram (const uint8_t *buffer, size_t len, zudp_dest *dest,
                     const uint8_t **payload, size_t *payload_len)
{
    uint8_t atyp;
    size_t offset;

    if (len < 4)
        return -1;
    if (buffer[0] != 0 || buffer[1] != 0)
        return -1;
    if (buffer[2] != 0)
        return -2;

    atyp = buffer[3];
    memset (dest, 0, sizeof (*dest));

    if (atyp == 1) {
        if (len < 10)
            return -1;
        dest->family = AF_INET;
        memcpy (dest->addr, buffer + 4, 4);
        dest->port = (uint16_t)((buffer[8] << 8) | buffer[9]);
        offset = 10;
    } else if (atyp == 4) {
        if (len < 22)
            return -1;
        dest->family = AF_INET6;
        memcpy (dest->addr, buffer + 4, 16);
        dest->port = (uint16_t)((buffer[20] << 8) | buffer[21]);
        offset = 22;
    } else if (atyp == 3) {
        return -3;
    } else {
        return -4;
    }

    *payload = buffer + offset;
    *payload_len = len - offset;
    return 0;
}

static void
zudp_forward (zudp_state *state, zudp_client *client, const zudp_dest *dest,
              const uint8_t *payload, size_t len, uint64_t now)
{
    struct sockaddr_storage ss;
    socklen_t slen;
    const uint8_t *data = payload;
    size_t data_len = len;
    int fd;
    ssize_t n;

    if (state->mode == ZUDP_MODE_BLOCK_QUIC && dest->port == 443)
        return;

    if (len > ZUDP_MAX_UDP_PAYLOAD) {
        zudp_log_throttled (state, &state->last_packet_log_ms,
                            "dropping an oversized UDP datagram");
        return;
    }

    if (dest->family == AF_INET)
        fd = client->out4_fd;
    else if (dest->family == AF_INET6)
        fd = zudp_client_out6 (state, client);
    else
        return;
    if (fd < 0)
        return;

    /* Fakes are sent from the client's own socket, so their replies (if any)
     * come back to the right flow. The budget is only charged when a fake was
     * actually sent. */
    if (state->mode == ZUDP_MODE_FAKE)
        zudp_send_fakes (state, client, fd, dest);

    /* Flowseal-style udplen. This is trailing UDP payload padding: extra zero
     * bytes after the QUIC packet, not a QUIC PADDING frame inside the packet.
     * Only the first few datagrams of a client are padded, and the target is
     * chosen from [pad_min, pad_max] so both bounds are honoured. */
    if (state->mode == ZUDP_MODE_FAKE && state->quic_padding &&
        dest->port == 443 && len > 0 && client->padding_budget > 0) {
        size_t target = zudp_random_range (state, (size_t)state->pad_min,
                                           (size_t)state->pad_max);

        client->padding_budget--;
        if (target > data_len && target <= ZUDP_MAX_UDP_PAYLOAD &&
            target <= sizeof (state->tx)) {
            memcpy (state->tx, payload, data_len);
            memset (state->tx + data_len, 0, target - data_len);
            data = state->tx;
            data_len = target;
        }
    }

    if (zudp_sockaddr_from_dest (dest, &ss, &slen) != 0)
        return;

    do {
        n = sendto (fd, data, data_len, 0, (struct sockaddr *)&ss, slen);
    } while (n < 0 && errno == EINTR);

    if (n >= 0)
        client->last_used_ms = now;
    else if (errno != EAGAIN && errno != EWOULDBLOCK)
        zudp_log_throttled (state, &state->last_packet_log_ms,
                            "could not forward a UDP datagram");
}

static void
zudp_send_reply (zudp_state *state, zudp_client *client,
                 const struct sockaddr_storage *from, socklen_t from_len,
                 const uint8_t *payload, size_t len)
{
    const struct sockaddr *sa = (const struct sockaddr *)from;
    size_t header_len;
    size_t total;
    uint8_t *out = state->tx;
    ssize_t n;

    if (sa->sa_family == AF_INET) {
        const struct sockaddr_in *sin = (const struct sockaddr_in *)from;

        if (from_len < sizeof (*sin))
            return;
        out[0] = 0;
        out[1] = 0;
        out[2] = 0;
        out[3] = 1;
        memcpy (out + 4, &sin->sin_addr, 4);
        memcpy (out + 8, &sin->sin_port, 2);
        header_len = 10;
    } else if (sa->sa_family == AF_INET6) {
        const struct sockaddr_in6 *sin6 = (const struct sockaddr_in6 *)from;

        if (from_len < sizeof (*sin6))
            return;
        out[0] = 0;
        out[1] = 0;
        out[2] = 0;
        out[3] = 4;
        memcpy (out + 4, &sin6->sin6_addr, 16);
        memcpy (out + 20, &sin6->sin6_port, 2);
        header_len = 22;
    } else {
        return;
    }

    if (len > sizeof (state->tx) - header_len)
        return;
    total = header_len + len;
    memcpy (out + header_len, payload, len);

    do {
        n = sendto (state->udp_fd, out, total, 0,
                    (const struct sockaddr *)&client->client,
                    client->client_len);
    } while (n < 0 && errno == EINTR);

    if (n >= 0)
        zudp_count_out (state);
    else if (errno != EAGAIN && errno != EWOULDBLOCK)
        zudp_log_throttled (state, &state->last_packet_log_ms,
                            "could not send a UDP reply to hev");
}

static void
zudp_read_udp (zudp_state *state)
{
    int batch;

    for (batch = 0; batch < ZUDP_READ_BATCH; batch++) {
        struct sockaddr_storage client;
        socklen_t client_len = sizeof (client);
        zudp_dest dest;
        const uint8_t *payload;
        size_t payload_len;
        ssize_t n;
        int res;

        n = recvfrom (state->udp_fd, state->rx, sizeof (state->rx), 0,
                      (struct sockaddr *)&client, &client_len);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK)
                break;
            zudp_log_throttled (state, &state->last_packet_log_ms,
                               "could not receive a UDP datagram");
            break;
        }

        res = zudp_parse_datagram (state->rx, (size_t)n, &dest, &payload,
                                   &payload_len);
        if (res == -2) {
            zudp_log_throttled (state, &state->last_packet_log_ms,
                                "dropping a fragmented SOCKS5 UDP datagram");
            continue;
        }
        if (res == -3) {
            zudp_log_throttled (state, &state->last_packet_log_ms,
                                "dropping a SOCKS5 UDP datagram with a domain "
                                "destination");
            continue;
        }
        if (res != 0) {
            zudp_log_throttled (state, &state->last_packet_log_ms,
                                "dropping a malformed SOCKS5 UDP datagram");
            continue;
        }

        zudp_count_in (state);

        /* A blocked QUIC datagram is dropped without opening a flow: there is
         * no socket that could ever receive a reply for it. */
        if (state->mode == ZUDP_MODE_BLOCK_QUIC && dest.port == 443)
            continue;

        {
            uint64_t now = zudp_now_ms ();
            zudp_client *flow = zudp_client_find (state, &client, client_len,
                                                  now);

            if (!flow)
                flow = zudp_client_create (state, &client, client_len, now);
            if (!flow)
                continue;

            zudp_forward (state, flow, &dest, payload, payload_len, now);
        }
    }
}

static void
zudp_read_replies (zudp_state *state, zudp_client *client, int fd)
{
    int batch;

    for (batch = 0; batch < ZUDP_READ_BATCH; batch++) {
        struct sockaddr_storage from;
        socklen_t from_len = sizeof (from);
        ssize_t n;

        n = recvfrom (fd, state->rx, sizeof (state->rx), 0,
                      (struct sockaddr *)&from, &from_len);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK)
                break;
            zudp_log_throttled (state, &state->last_packet_log_ms,
                               "could not receive a UDP reply");
            break;
        }

        zudp_send_reply (state, client, &from, from_len, state->rx,
                         (size_t)n);
        client->last_used_ms = zudp_now_ms ();
    }
}

static void
zudp_control_close (zudp_state *state, zudp_ctrl *control, const char *reason)
{
    if (control->fd >= 0)
        close (control->fd);
    memset (control, 0, sizeof (*control));
    control->fd = -1;

    if (reason)
        zudp_log_throttled (state, &state->last_control_log_ms, reason);
}

static void
zudp_control_consume (zudp_ctrl *control, size_t count)
{
    if (count >= control->in_len) {
        control->in_len = 0;
        return;
    }
    memmove (control->in, control->in + count, control->in_len - count);
    control->in_len -= count;
}

static void
zudp_control_failure (zudp_ctrl *control, uint8_t code)
{
    control->out[0] = 5;
    control->out[1] = code;
    control->out[2] = 0;
    control->out[3] = 1;
    memset (control->out + 4, 0, 6);
    control->out_len = 10;
    control->out_off = 0;
    control->close_after_flush = 1;
}

static void
zudp_control_success (zudp_state *state, zudp_ctrl *control)
{
    control->out[0] = 5;
    control->out[1] = 0;
    control->out[2] = 0;
    control->out[3] = 1;
    control->out[4] = 127;
    control->out[5] = 0;
    control->out[6] = 0;
    control->out[7] = 1;
    control->out[8] = (uint8_t)((state->port >> 8) & 0xff);
    control->out[9] = (uint8_t)(state->port & 0xff);
    control->out_len = 10;
    control->out_off = 0;
    control->state = ZUDP_CTRL_READY;
}

static void
zudp_control_flush (zudp_state *state, zudp_ctrl *control)
{
    if (control->fd < 0)
        return;

    while (control->out_off < control->out_len) {
        ssize_t n = send (control->fd, control->out + control->out_off,
                          control->out_len - control->out_off,
                          ZUDP_SEND_FLAGS);
        if (n > 0) {
            control->out_off += (size_t)n;
            control->last_activity_ms = zudp_now_ms ();
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            return;
        } else {
            zudp_control_close (state, control, "control connection write error");
            return;
        }
    }

    control->out_off = 0;
    control->out_len = 0;
    if (control->close_after_flush) {
        zudp_control_close (state, control, NULL);
        return;
    }
}

static void
zudp_control_process (zudp_state *state, zudp_ctrl *control)
{
    while (!control->close_after_flush && control->fd >= 0) {
        if (control->out_off < control->out_len)
            return;

        if (control->state == ZUDP_CTRL_GREETING) {
            size_t need;
            int no_auth = 0;
            size_t i;

            if (control->in_len < 2)
                return;
            if (control->in[0] != 5) {
                zudp_control_close (state, control,
                                    "control: bad SOCKS version");
                return;
            }
            need = 2 + (size_t)control->in[1];
            if (need > sizeof (control->in)) {
                zudp_control_close (state, control,
                                    "control: oversized greeting");
                return;
            }
            if (control->in_len < need)
                return;

            for (i = 0; i < control->in[1]; i++) {
                if (control->in[2 + i] == 0) {
                    no_auth = 1;
                    break;
                }
            }

            control->out[0] = 5;
            control->out[1] = no_auth ? 0 : 0xff;
            control->out_len = 2;
            control->out_off = 0;
            zudp_control_consume (control, need);

            if (!no_auth) {
                control->close_after_flush = 1;
            } else {
                control->state = ZUDP_CTRL_REQUEST;
            }
            zudp_control_flush (state, control);
            continue;
        }

        if (control->state == ZUDP_CTRL_REQUEST) {
            size_t address_len;
            size_t need;
            uint8_t atyp;
            uint8_t command;

            if (control->in_len < 4)
                return;
            if (control->in[0] != 5 || control->in[2] != 0) {
                zudp_control_close (state, control, "control: bad request");
                return;
            }

            command = control->in[1];
            atyp = control->in[3];
            if (atyp == 3) {
                /* Domain names are not supported for UDP ASSOCIATE. Consume
                 * the complete request before replying so close() cannot turn
                 * the response into a reset on stacks that dislike unread
                 * input, then reply REP=8 and close after the flush. */
                if (control->in_len < 5)
                    return;
                address_len = 1 + (size_t)control->in[4];
                need = 4 + address_len + 2;
                if (need > sizeof (control->in)) {
                    zudp_control_close (state, control,
                                        "control: oversized request");
                    return;
                }
                if (control->in_len < need)
                    return;
                zudp_control_consume (control, need);
                zudp_control_failure (control, 8);
                zudp_control_flush (state, control);
                return;
            }

            if (atyp == 1) {
                address_len = 4;
            } else if (atyp == 4) {
                address_len = 16;
            } else {
                zudp_control_failure (control, 8);
                zudp_control_flush (state, control);
                return;
            }

            need = 4 + address_len + 2;
            if (need > sizeof (control->in)) {
                zudp_control_close (state, control,
                                    "control: oversized request");
                return;
            }
            if (control->in_len < need)
                return;

            if (command != 3) {
                zudp_control_failure (control, 7);
            } else {
                zudp_control_success (state, control);
            }

            zudp_control_consume (control, need);
            zudp_control_flush (state, control);
            continue;
        }

        /* After the handshake there is nothing to read. Discard keepalives. */
        control->in_len = 0;
        return;
    }
}

static void
zudp_control_read (zudp_state *state, zudp_ctrl *control)
{
    int batch;

    for (batch = 0; batch < 8; batch++) {
        ssize_t n;

        if (control->fd < 0)
            return;

        if (control->in_len == sizeof (control->in)) {
            zudp_control_close (state, control, "control: input buffer full");
            return;
        }

        n = recv (control->fd, control->in + control->in_len,
                  sizeof (control->in) - control->in_len, 0);
        if (n > 0) {
            control->in_len += (size_t)n;
            control->last_activity_ms = zudp_now_ms ();
            zudp_control_process (state, control);
        } else if (n == 0) {
            zudp_control_close (state, control, NULL);
            return;
        } else if (errno == EINTR) {
            continue;
        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
            return;
        } else {
            zudp_control_close (state, control,
                                "control connection read error");
            return;
        }
    }
}

static void
zudp_expire_controls (zudp_state *state, uint64_t now)
{
    int expired = 0;
    int i;

    for (i = 0; i < ZUDP_MAX_CONTROLS; i++) {
        zudp_ctrl *control = &state->controls[i];
        uint64_t limit;

        if (control->fd < 0)
            continue;

        limit = control->state == ZUDP_CTRL_READY
                    ? ZUDP_CTRL_READY_TIMEOUT_MS
                    : ZUDP_CTRL_HANDSHAKE_TIMEOUT_MS;
        if (now - control->last_activity_ms < limit)
            continue;

        zudp_control_close (state, control, NULL);
        expired++;
    }

    if (expired > 0)
        zudp_log_throttled (state, &state->last_control_log_ms,
                            "control: closed idle connections");
}

static int
zudp_evict_idle_control (zudp_state *state, uint64_t now)
{
    zudp_ctrl *oldest = NULL;
    int i;

    for (i = 0; i < ZUDP_MAX_CONTROLS; i++) {
        zudp_ctrl *control = &state->controls[i];

        if (control->fd < 0)
            continue;
        if (now - control->last_activity_ms < ZUDP_CTRL_EVICT_IDLE_MS)
            continue;
        if (!oldest || control->last_activity_ms < oldest->last_activity_ms)
            oldest = control;
    }

    if (!oldest)
        return 0;

    zudp_control_close (state, oldest, NULL);
    return 1;
}

static int
zudp_evict_newest_client (zudp_state *state)
{
    zudp_client *newest = NULL;
    int i;

    for (i = 0; i < ZUDP_MAX_CLIENTS; i++) {
        zudp_client *client = &state->clients[i];

        if (!client->used)
            continue;
        if (!newest || client->created_ms > newest->created_ms)
            newest = client;
    }

    if (!newest)
        return 0;

    zudp_client_close (state, newest);
    return 1;
}

static void
zudp_accept_controls (zudp_state *state, uint64_t now)
{
    int i;

    for (i = 0; i < ZUDP_MAX_CONTROLS; i++) {
        struct sockaddr_storage addr;
        socklen_t addr_len = sizeof (addr);
        int fd;
        int slot;

        fd = accept (state->listen_fd, (struct sockaddr *)&addr, &addr_len);
        if (fd < 0) {
            if (errno == EINTR)
                continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK)
                return;
            if (errno == EMFILE || errno == ENFILE) {
                /* Free one fd, then leave the pending connection queued and
                 * stop polling the listener for a moment. Re-entering accept
                 * immediately would spin while the process is out of fds. */
                if (!zudp_evict_idle_control (state, now))
                    (void)zudp_evict_newest_client (state);
                state->accept_backoff_until_ms = now + ZUDP_ACCEPT_BACKOFF_MS;
                zudp_log_throttled (state, &state->last_control_log_ms,
                                    "control: out of file descriptors; "
                                    "backing off");
                return;
            }
            zudp_log_throttled (state, &state->last_control_log_ms,
                               "control: accept failed");
            return;
        }

        for (slot = 0; slot < ZUDP_MAX_CONTROLS; slot++) {
            if (state->controls[slot].fd < 0)
                break;
        }
        if (slot == ZUDP_MAX_CONTROLS) {
            zudp_log_throttled (state, &state->last_control_log_ms,
                               "control: too many connections");
            close (fd);
            continue;
        }

        if (zudp_set_nonblock (fd) != 0) {
            zudp_log_throttled (state, &state->last_control_log_ms,
                               "control: cannot make the connection "
                               "non-blocking");
            close (fd);
            continue;
        }
        zudp_set_nosigpipe (fd);
        memset (&state->controls[slot], 0, sizeof (state->controls[slot]));
        state->controls[slot].fd = fd;
        state->controls[slot].state = ZUDP_CTRL_GREETING;
        state->controls[slot].last_activity_ms = now;
    }
}

static void
zudp_close_fds (zudp_state *state)
{
    int i;

    if (state->listen_fd >= 0)
        close (state->listen_fd);
    if (state->udp_fd >= 0)
        close (state->udp_fd);
    if (state->wake_r >= 0)
        close (state->wake_r);
    if (state->wake_w >= 0)
        close (state->wake_w);

    state->listen_fd = -1;
    state->udp_fd = -1;
    state->wake_r = -1;
    state->wake_w = -1;

    for (i = 0; i < ZUDP_MAX_CONTROLS; i++) {
        if (state->controls[i].fd >= 0)
            close (state->controls[i].fd);
        state->controls[i].fd = -1;
    }

    for (i = 0; i < ZUDP_MAX_CLIENTS; i++)
        zudp_client_close (state, &state->clients[i]);
}

static int
zudp_open_sockets (zudp_state *state)
{
    struct sockaddr_in addr4;
    int one = 1;

    state->listen_fd = socket (AF_INET, SOCK_STREAM, 0);
    if (state->listen_fd < 0) {
        zudp_log (state, "bind: socket(TCP) failed: %s", strerror (errno));
        return -1;
    }
    (void)setsockopt (state->listen_fd, SOL_SOCKET, SO_REUSEADDR, &one,
                      sizeof (one));
    zudp_set_nosigpipe (state->listen_fd);
    if (zudp_set_nonblock (state->listen_fd) != 0) {
        zudp_log (state, "bind: cannot make the TCP listener non-blocking");
        return -1;
    }

    memset (&addr4, 0, sizeof (addr4));
    ZUDP_SET_SIN_LEN (&addr4);
    addr4.sin_family = AF_INET;
    addr4.sin_port = htons ((uint16_t)state->port);
    addr4.sin_addr.s_addr = htonl (INADDR_LOOPBACK);
    if (bind (state->listen_fd, (struct sockaddr *)&addr4, sizeof (addr4)) !=
        0) {
        zudp_log (state, "bind: 127.0.0.1:%d TCP failed: %s", state->port,
                  strerror (errno));
        return -1;
    }
    if (listen (state->listen_fd, 16) != 0) {
        zudp_log (state, "bind: listen on 127.0.0.1:%d failed: %s", state->port,
                  strerror (errno));
        return -1;
    }

    state->udp_fd = socket (AF_INET, SOCK_DGRAM, 0);
    if (state->udp_fd < 0) {
        zudp_log (state, "bind: socket(UDP) failed: %s", strerror (errno));
        return -1;
    }
    zudp_set_nosigpipe (state->udp_fd);
    if (zudp_set_nonblock (state->udp_fd) != 0) {
        zudp_log (state, "bind: cannot make the UDP socket non-blocking");
        return -1;
    }
    if (bind (state->udp_fd, (struct sockaddr *)&addr4, sizeof (addr4)) != 0) {
        zudp_log (state, "bind: 127.0.0.1:%d UDP failed: %s", state->port,
                  strerror (errno));
        return -1;
    }

    {
        int pair[2];
        if (pipe (pair) != 0) {
            zudp_log (state, "bind: pipe failed: %s", strerror (errno));
            return -1;
        }
        state->wake_r = pair[0];
        state->wake_w = pair[1];
        if (zudp_set_nonblock (state->wake_r) != 0 ||
            zudp_set_nonblock (state->wake_w) != 0) {
            zudp_log (state, "bind: cannot make the wake pipe non-blocking");
            return -1;
        }
    }

    zudp_log (state, "listening on 127.0.0.1:%d (TCP control + UDP)",
              state->port);
    return 0;
}

static void *
zudp_thread_main (void *arg)
{
    zudp_state *state = arg;

    for (;;) {
        struct pollfd fds[ZUDP_POLL_COUNT];
        uint64_t now;
        uint64_t backoff;
        int stop;
        int i;
        int res;
        int timeout;

        pthread_mutex_lock (&g_lock);
        stop = state->stop;
        pthread_mutex_unlock (&g_lock);
        if (stop)
            break;

        now = zudp_now_ms ();
        backoff = state->accept_backoff_until_ms;

        memset (fds, 0, sizeof (fds));
        fds[ZUDP_POLL_LISTEN].fd = state->listen_fd;
        fds[ZUDP_POLL_LISTEN].events = now >= backoff ? POLLIN : 0;
        fds[ZUDP_POLL_UDP].fd = state->udp_fd;
        fds[ZUDP_POLL_UDP].events = POLLIN;
        fds[ZUDP_POLL_WAKE].fd = state->wake_r;
        fds[ZUDP_POLL_WAKE].events = POLLIN;

        for (i = 0; i < ZUDP_MAX_CONTROLS; i++) {
            zudp_ctrl *control = &state->controls[i];
            struct pollfd *pfd = &fds[ZUDP_POLL_CTRL_BASE + i];

            pfd->fd = control->fd;
            if (control->fd >= 0) {
                pfd->events = POLLIN;
                if (control->out_off < control->out_len)
                    pfd->events |= POLLOUT;
            }
        }

        for (i = 0; i < ZUDP_MAX_CLIENTS; i++) {
            zudp_client *client = &state->clients[i];

            fds[ZUDP_POLL_CLIENT_BASE + i * 2].fd =
                client->used ? client->out4_fd : -1;
            fds[ZUDP_POLL_CLIENT_BASE + i * 2].events = POLLIN;
            fds[ZUDP_POLL_CLIENT_BASE + i * 2 + 1].fd =
                client->used ? client->out6_fd : -1;
            fds[ZUDP_POLL_CLIENT_BASE + i * 2 + 1].events = POLLIN;
        }

        /* Bounded sleep so idle controls/clients expire even without traffic,
         * and so a short accept backoff can retry promptly. */
        timeout = ZUDP_POLL_TIMEOUT_MS;
        if (now < backoff) {
            uint64_t wait_ms = backoff - now;

            if (wait_ms < (uint64_t)timeout)
                timeout = (int)wait_ms;
        }
        if (timeout < 1)
            timeout = 1;

        res = poll (fds, ZUDP_POLL_COUNT, timeout);
        if (res < 0) {
            if (errno == EINTR)
                continue;
            zudp_log (state, "poll failed: %s", strerror (errno));
            break;
        }

        now = zudp_now_ms ();

        pthread_mutex_lock (&g_lock);
        stop = state->stop;
        pthread_mutex_unlock (&g_lock);

        if (fds[ZUDP_POLL_WAKE].revents & POLLIN) {
            uint8_t sink[64];
            for (;;) {
                ssize_t n = read (state->wake_r, sink, sizeof (sink));
                if (n > 0)
                    continue;
                if (n < 0 && errno == EINTR)
                    continue;
                break;
            }
        }
        if (stop)
            break;

        /* Replies first. Accept/UDP processing below can evict a client and
         * reuse its slot, so no stale poll entry may be applied afterwards. */
        for (i = 0; i < ZUDP_MAX_CLIENTS; i++) {
            zudp_client *client = &state->clients[i];
            struct pollfd *p4 = &fds[ZUDP_POLL_CLIENT_BASE + i * 2];
            struct pollfd *p6 = &fds[ZUDP_POLL_CLIENT_BASE + i * 2 + 1];

            if (!client->used)
                continue;

            if (client->out4_fd >= 0 && p4->fd == client->out4_fd &&
                p4->revents) {
                if (p4->revents & POLLNVAL) {
                    zudp_client_close (state, client);
                } else if (p4->revents & (POLLIN | POLLERR)) {
                    zudp_read_replies (state, client, client->out4_fd);
                }
            }

            if (!client->used)
                continue;

            if (client->out6_fd >= 0 && p6->fd == client->out6_fd &&
                p6->revents) {
                if (p6->revents & POLLNVAL) {
                    zudp_client_close (state, client);
                } else if (p6->revents & (POLLIN | POLLERR)) {
                    zudp_read_replies (state, client, client->out6_fd);
                }
            }
        }

        for (i = 0; i < ZUDP_MAX_CONTROLS; i++) {
            zudp_ctrl *control = &state->controls[i];
            struct pollfd *pfd = &fds[ZUDP_POLL_CTRL_BASE + i];
            short revents;

            if (control->fd < 0)
                continue;

            revents = pfd->revents;
            if (!revents)
                continue;

            if (revents & (POLLERR | POLLNVAL)) {
                zudp_control_close (state, control,
                                    "control connection error");
                continue;
            }

            if (revents & POLLIN)
                zudp_control_read (state, control);
            if (control->fd >= 0 && (revents & POLLOUT)) {
                zudp_control_flush (state, control);
                /* The request may already be buffered behind a partial write. */
                if (control->fd >= 0)
                    zudp_control_process (state, control);
            }
            if (control->fd >= 0 &&
                (revents & POLLHUP) == 0 && control->close_after_flush &&
                control->out_off == control->out_len)
                zudp_control_close (state, control, NULL);

            if (control->fd >= 0 && (revents & POLLHUP))
                zudp_control_close (state, control,
                                    "control connection closed");
        }

        if (fds[ZUDP_POLL_LISTEN].revents & POLLIN)
            zudp_accept_controls (state, now);

        if (fds[ZUDP_POLL_UDP].revents & (POLLIN | POLLERR))
            zudp_read_udp (state);

        zudp_expire_clients (state, now);
        zudp_expire_controls (state, now);
    }

    pthread_mutex_lock (&g_lock);
    state->running = 0;
    pthread_mutex_unlock (&g_lock);
    zudp_log (state, "event loop stopped");
    return NULL;
}

static void
zudp_free_state (zudp_state *state)
{
    if (!state)
        return;
    zudp_ipset_free (&state->ipset);
    if (state->log_fd >= 0)
        close (state->log_fd);
    free (state);
}

static void
zudp_stop_locked (void)
{
    zudp_state *state;

    pthread_mutex_lock (&g_lock);
    state = g_state;
    if (!state) {
        pthread_mutex_unlock (&g_lock);
        return;
    }
    state->stop = 1;
    pthread_mutex_unlock (&g_lock);

    if (state->wake_w >= 0) {
        const char byte = 0;
        ssize_t n;
        do {
            n = write (state->wake_w, &byte, 1);
        } while (n < 0 && errno == EINTR);
    }

    pthread_join (g_thread, NULL);

    pthread_mutex_lock (&g_lock);
    state->running = 0;
    g_state = NULL;
    pthread_mutex_unlock (&g_lock);

    zudp_log (state, "stopped");
    zudp_close_fds (state);
    zudp_free_state (state);
}

int
zudp_start (int port, int mode, int ttl, int repeats, int quic_fake,
            int quic_padding, int pad_min, int pad_max, int discord_voice,
            int game_filter, const char *quic_path, const char *discord_path,
            const char *game_path, const char *ipset_path,
            const char *log_path)
{
    zudp_state *state;
    int i;
    int res;

    pthread_mutex_lock (&g_lifecycle);
    zudp_stop_locked ();

    if (port <= 0 || port > 65535) {
        pthread_mutex_unlock (&g_lifecycle);
        return -1;
    }
    if (mode < ZUDP_MODE_OFF || mode > ZUDP_MODE_BLOCK_QUIC) {
        pthread_mutex_unlock (&g_lifecycle);
        return -1;
    }
    if (mode == ZUDP_MODE_OFF) {
        pthread_mutex_unlock (&g_lifecycle);
        return 0;
    }

    state = calloc (1, sizeof (*state));
    if (!state) {
        pthread_mutex_unlock (&g_lifecycle);
        return -1;
    }

    state->listen_fd = -1;
    state->udp_fd = -1;
    state->wake_r = -1;
    state->wake_w = -1;
    state->log_fd = -1;
    for (i = 0; i < ZUDP_MAX_CONTROLS; i++) {
        state->controls[i].fd = -1;
        state->controls[i].state = ZUDP_CTRL_GREETING;
    }
    for (i = 0; i < ZUDP_MAX_CLIENTS; i++) {
        state->clients[i].out4_fd = -1;
        state->clients[i].out6_fd = -1;
    }

    /* Seed the padding RNG once, outside the event loop. */
    state->rng = zudp_now_ms () ^ ((uint64_t)(unsigned)getpid () << 32) ^
                 (uint64_t)(uintptr_t)state;
    if (state->rng == 0)
        state->rng = 0x9e3779b97f4a7c15ull;

    state->port = port;
    state->mode = mode;
    state->ttl = ttl < 1 ? 1 : (ttl > 255 ? 255 : ttl);
    state->repeats = repeats < 1 ? 1 : (repeats > 20 ? 20 : repeats);
    state->quic_fake = quic_fake != 0;
    state->quic_padding = quic_padding != 0;
    state->pad_min = pad_min < 0 ? 0 : pad_min;
    if (state->pad_min > ZUDP_MAX_UDP_PAYLOAD)
        state->pad_min = ZUDP_MAX_UDP_PAYLOAD;
    state->pad_max = pad_max < state->pad_min ? state->pad_min : pad_max;
    if (state->pad_max > ZUDP_MAX_UDP_PAYLOAD)
        state->pad_max = ZUDP_MAX_UDP_PAYLOAD;
    state->discord_voice = discord_voice != 0;
    state->game_filter = game_filter != 0;

    if (log_path && log_path[0]) {
        state->log_fd = open (log_path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    }

    zudp_log (state, "starting: port=%d mode=%s ttl=%d repeats=%d",
              state->port, zudp_mode_name (state->mode), state->ttl,
              state->repeats);

    if (state->mode == ZUDP_MODE_FAKE && state->quic_fake)
        state->quic_len =
            zudp_load_blob (state, quic_path, state->quic_blob, "QUIC");
    else
        zudp_log (state, "QUIC fake: disabled");
    if (state->mode == ZUDP_MODE_FAKE && state->discord_voice)
        state->discord_len =
            zudp_load_blob (state, discord_path, state->discord_blob, "Discord");
    else
        zudp_log (state, "Discord fake: disabled");
    if (state->mode == ZUDP_MODE_FAKE && state->game_filter)
        state->game_len =
            zudp_load_blob (state, game_path, state->game_blob, "game");
    else
        zudp_log (state, "game fake: disabled");
    if (state->mode == ZUDP_MODE_FAKE && state->game_filter)
        zudp_load_ipset (state, ipset_path);
    else
        zudp_log (state, "ipset: disabled");

    res = zudp_open_sockets (state);
    if (res != 0) {
        zudp_log (state, "start failed");
        zudp_close_fds (state);
        zudp_free_state (state);
        pthread_mutex_unlock (&g_lifecycle);
        return -1;
    }

    state->running = 1;

    {
        pthread_attr_t attr;
        int err;

        pthread_attr_init (&attr);
        pthread_attr_setstacksize (&attr, 512 * 1024);
        err = pthread_create (&g_thread, &attr, zudp_thread_main, state);
        pthread_attr_destroy (&attr);
        if (err != 0) {
            zudp_log (state, "start failed: pthread_create: %s",
                      strerror (err));
            state->running = 0;
            zudp_close_fds (state);
            zudp_free_state (state);
            pthread_mutex_unlock (&g_lifecycle);
            return -1;
        }
    }

    pthread_mutex_lock (&g_lock);
    g_state = state;
    pthread_mutex_unlock (&g_lock);

    zudp_log (state, "started");

    pthread_mutex_unlock (&g_lifecycle);
    return 0;
}

void
zudp_stop (void)
{
    pthread_mutex_lock (&g_lifecycle);
    zudp_stop_locked ();
    pthread_mutex_unlock (&g_lifecycle);
}

int
zudp_is_running (void)
{
    int running;

    pthread_mutex_lock (&g_lock);
    running = g_state && g_state->running;
    pthread_mutex_unlock (&g_lock);
    return running;
}

uint64_t
zudp_packets_in (void)
{
    uint64_t value = 0;

    pthread_mutex_lock (&g_lock);
    if (g_state)
        value = g_state->packets_in;
    pthread_mutex_unlock (&g_lock);
    return value;
}

uint64_t
zudp_packets_out (void)
{
    uint64_t value = 0;

    pthread_mutex_lock (&g_lock);
    if (g_state)
        value = g_state->packets_out;
    pthread_mutex_unlock (&g_lock);
    return value;
}
