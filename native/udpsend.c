/*
 * udpsend (2026-11-30, dn8.bridge 0.3.x): stdin lines -> one UDP datagram per line to <dest>:<port>.
 * For carrot's UDP 7706 (carrot_man_thread: recvfrom(4096) -> json.loads -> carrot_serv.update()).
 * No connection, so nothing on the comma can go stale or block (the TCP 7712 problem).
 *
 *   udpsend <dest_ip> <port> [statefile]                       send only (as before)
 *   udpsend <dest> <port> <statefile> <listen_port>            send + listen (carrot status on 7705)
 *     <dest> = an IPv4 address, "auto", or "auto:<ip>" (auto with a starting guess)
 *
 * Sending (both modes):
 * - stdin is read with read(2) into our own line buffer; a line is sent only when its '\n' has arrived;
 *   the newline (and a '\r' before it) is not sent; empty lines are skipped; a partial line at EOF is never sent.
 * - One sendto() per line, MSG_DONTWAIT. Any send error: the line is dropped and counted. No retry, no blocking.
 * - Lines longer than 4000 bytes are dropped and counted (carrot reads at most 4096 per datagram).
 * - Exits 0 when stdin closes, after writing the state file once more.
 *
 * Listen mode (4th argument):
 * - One socket bound to 0.0.0.0:<listen_port> (SO_REUSEADDR, non-blocking) for both receiving and sending;
 *   poll() on stdin and the socket.
 * - carrot sends a JSON status to UDP 7705: to the subnet broadcast about once a second while it has no remote,
 *   and unicast to its remote about every 0.2 s while it is receiving our datagrams. A received datagram is VALID
 *   if it is at most 4096 bytes and contains the bytes "Carrot2". It is not parsed and its content is not kept.
 * - dest <ip>: always send there; count only valid datagrams from that address (others: "other").
 *   dest auto: nothing is sent until the first valid datagram; its source address becomes the peer.
 *     Lines read while there is no peer are dropped and counted ("nodest").
 *   dest auto:<ip>: send to <ip> at once; the first valid datagram confirms or replaces it.
 *   Peer change (auto modes): another source replaces the peer only when the peer has been silent more than 3 s;
 *     otherwise its datagrams are counted as "other".
 * - Known limit (accepted, 11-30): any host on the hotspot that sends "Carrot2" to this port while the real
 *   comma has been silent for 3 s could become the peer. The hotspot is the owner's; the status has no position.
 *
 * statefile (optional in send-only mode): rewritten atomically (tmp + rename) every 60 s in send-only mode,
 * every 5 s in listen mode (keep it on tmpfs, e.g. /dev, not on flash), and at exit:
 *   "sent N errors N toolong N partial N last_errno N up S"                        send-only
 *   "... peer <ip|none> dest <ip|none> rx N rx5 N rx_age S other N nodest N"     listen mode
 *   rx = valid datagrams from the peer in total, rx5 = in the last 5 s window, rx_age = seconds since the last
 *   one (-1 if never).
 * Plain POSIX: builds on a desktop host for testing and static for the head unit (arm-linux-gnueabi).
 */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#define MAXLINE 4000
#define MAXRX 4096
#define PEER_SILENT_MS 3000
#define STATE_MS_LISTEN 5000
#define STATE_MS_SEND 60000

static unsigned long n_sent, n_err, n_long, n_partial, n_rx, n_rx5, n_other, n_nodest;
static int last_errno;
static long long t_start, t_state, t_lastrx = -1;
static const char *statefile;
static int listen_mode;
static int have_dest, have_peer;
static struct sockaddr_in dest;		/* where lines go (port = <port>) */
static struct in_addr peer;		/* confirmed carrot address */

static long long now_ms(void)
{
	struct timeval tv;
	gettimeofday(&tv, NULL);
	return (long long)tv.tv_sec * 1000 + tv.tv_usec / 1000;
}

static void write_state(void)
{
	char tmp[512], pb[INET_ADDRSTRLEN] = "none", db[INET_ADDRSTRLEN] = "none";
	FILE *f;
	long long now = now_ms();
	if (!statefile)
		return;
	snprintf(tmp, sizeof(tmp), "%s.tmp", statefile);
	f = fopen(tmp, "w");
	if (f) {
		fprintf(f, "sent %lu errors %lu toolong %lu partial %lu last_errno %d up %lld",
			n_sent, n_err, n_long, n_partial, last_errno, (now - t_start) / 1000);
		if (listen_mode) {
			if (have_peer)
				inet_ntop(AF_INET, &peer, pb, sizeof(pb));
			if (have_dest)
				inet_ntop(AF_INET, &dest.sin_addr, db, sizeof(db));
			fprintf(f, " peer %s dest %s rx %lu rx5 %lu rx_age %lld other %lu nodest %lu",
				pb, db, n_rx, n_rx5, t_lastrx < 0 ? -1LL : (now - t_lastrx) / 1000, n_other, n_nodest);
		}
		fprintf(f, "\n");
		fclose(f);
		rename(tmp, statefile);
	}
	t_state = now;
	n_rx5 = 0;
}

static void send_line(int fd, const char *b, size_t n)
{
	if (!have_dest) {
		n_nodest++;
		return;
	}
	if (sendto(fd, b, n, MSG_DONTWAIT, (struct sockaddr *)&dest, sizeof(dest)) == (ssize_t)n) {
		n_sent++;
	} else {
		n_err++;
		last_errno = errno;
	}
}

static int contains(const char *h, size_t hn, const char *n)
{
	size_t nn = strlen(n), i;
	for (i = 0; i + nn <= hn; i++)
		if (memcmp(h + i, n, nn) == 0)
			return 1;
	return 0;
}

static void on_datagram(const char *b, ssize_t n, struct sockaddr_in *from, int fixed)
{
	long long now = now_ms();
	if (n < 0 || n > MAXRX || !contains(b, (size_t)n, "Carrot2"))
		return;					/* not carrot's status: ignore, keep nothing */
	if (fixed) {
		if (from->sin_addr.s_addr != dest.sin_addr.s_addr) {
			n_other++;
			return;
		}
	} else if (!have_peer) {
		peer = from->sin_addr;			/* first valid datagram: confirms or replaces the guess */
		have_peer = 1;
	} else if (from->sin_addr.s_addr != peer.s_addr) {
		if (t_lastrx >= 0 && now - t_lastrx <= PEER_SILENT_MS) {
			n_other++;
			return;
		}
		peer = from->sin_addr;			/* the old peer has been silent > 3 s */
		n_rx = 0;
	}
	if (fixed) {
		peer = dest.sin_addr;
		have_peer = 1;
	} else {
		dest.sin_addr = peer;
		have_dest = 1;
	}
	n_rx++;
	n_rx5++;
	t_lastrx = now;
}

int main(int argc, char **argv)
{
	static char buf[MAXLINE + 1];
	static char rx[MAXRX + 1];
	char in[8192];
	size_t len = 0;
	int fd, toolong = 0, fixed = 1, eof = 0;
	const char *d;

	if (argc < 3 || argc > 5 || (argc == 5 && atoi(argv[4]) <= 0)) {
		fprintf(stderr, "usage: udpsend <dest_ip> <port> [statefile]\n"
				"       udpsend <ip|auto|auto:ip> <port> <statefile> <listen_port>\n");
		return 2;
	}
	listen_mode = argc == 5;
	statefile = argc >= 4 ? argv[3] : NULL;
	memset(&dest, 0, sizeof(dest));
	dest.sin_family = AF_INET;
	dest.sin_port = htons((unsigned short)atoi(argv[2]));
	if (atoi(argv[2]) <= 0) {
		fprintf(stderr, "udpsend: bad port\n");
		return 2;
	}
	d = argv[1];
	if (listen_mode && strncmp(d, "auto", 4) == 0) {
		fixed = 0;
		if (d[4] == ':') {
			if (inet_pton(AF_INET, d + 5, &dest.sin_addr) != 1) {
				fprintf(stderr, "udpsend: bad address\n");
				return 2;
			}
			have_dest = 1;
		} else if (d[4] != 0) {
			fprintf(stderr, "udpsend: bad address\n");
			return 2;
		}
	} else {
		if (inet_pton(AF_INET, d, &dest.sin_addr) != 1) {
			fprintf(stderr, "udpsend: bad address\n");
			return 2;
		}
		have_dest = 1;
	}
	signal(SIGPIPE, SIG_IGN);
	fd = socket(AF_INET, SOCK_DGRAM, 0);
	if (fd < 0) {
		perror("udpsend: socket");
		return 2;
	}
	if (listen_mode) {
		struct sockaddr_in me;
		int one = 1;
		setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
		memset(&me, 0, sizeof(me));
		me.sin_family = AF_INET;
		me.sin_addr.s_addr = htonl(INADDR_ANY);
		me.sin_port = htons((unsigned short)atoi(argv[4]));
		if (bind(fd, (struct sockaddr *)&me, sizeof(me)) < 0) {
			perror("udpsend: bind");
			return 2;
		}
		fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK);
	}
	t_start = t_state = now_ms();
	write_state();

	while (!eof) {
		struct pollfd p[2];
		int np = 1, timeout = -1;
		long long period = listen_mode ? STATE_MS_LISTEN : STATE_MS_SEND;
		p[0].fd = 0;
		p[0].events = POLLIN;
		p[0].revents = 0;
		if (listen_mode) {
			p[1].fd = fd;
			p[1].events = POLLIN;
			p[1].revents = 0;
			np = 2;
		}
		if (statefile) {
			long long left = t_state + period - now_ms();
			timeout = left < 0 ? 0 : (int)left;
		}
		if (poll(p, np, timeout) < 0 && errno != EINTR)
			break;
		if (listen_mode && (p[1].revents & POLLIN)) {
			for (;;) {
				struct sockaddr_in from;
				socklen_t fl = sizeof(from);
				ssize_t k = recvfrom(fd, rx, sizeof(rx), 0, (struct sockaddr *)&from, &fl);
				if (k < 0)
					break;			/* EAGAIN: drained */
				on_datagram(rx, k, &from, fixed);
			}
		}
		if (p[0].revents & (POLLIN | POLLHUP | POLLERR)) {
			ssize_t k = read(0, in, sizeof(in));
			ssize_t i;
			if (k < 0 && errno == EINTR)
				continue;
			if (k <= 0) {
				eof = 1;
			} else {
				for (i = 0; i < k; i++) {
					char c = in[i];
					if (c == '\n') {
						if (toolong) {
							n_long++;
						} else {
							size_t n = len;
							if (n > 0 && buf[n - 1] == '\r')
								n--;
							if (n > 0)
								send_line(fd, buf, n);
						}
						len = 0;
						toolong = 0;
					} else if (!toolong) {
						if (len < MAXLINE)
							buf[len++] = c;
						else
							toolong = 1;
					}
				}
			}
		}
		if (statefile && now_ms() - t_state >= period)
			write_state();
	}
	if (len > 0 || toolong)
		n_partial++;
	write_state();
	close(fd);
	return 0;
}
