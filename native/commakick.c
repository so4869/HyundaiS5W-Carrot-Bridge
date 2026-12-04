/*
 * commakick (2026-11-30, dn8.bridge): before the bridge connects to carrot (TCP 7712), close every
 * connection the comma still holds from this head unit's IP on port 7712.
 *
 * Why: carrot_navi_tcp_server serves ONE connection at a time and blocks in readline() on it.
 * If the head unit restarts while the comma stays up, the old connection never gets FIN/RST,
 * and carrot waits on it for about 2 h (default keepalive) while our new connection queues unread.
 *
 * How: Carrot Web (comma:7000) has a terminal over WebSocket (/ws/terminal_pty). This program opens it,
 * types one command, reads the reply and leaves:
 *   n=$(sudo -n ss -K dst <myip> sport = :7712 | tail -n +2 | wc -l); echo DN8K<pid>x<time>=$n
 * The marker is new every run: the server replays the old screen on connect, and an old answer line must never
 * count (11-30: a fixed marker matched a replayed line, the helper returned early, and ss -K then cut the NEW
 * bridge connection). The echo of the typed command has "=$n", not a digit, so it never matches either.
 * Size 100x30 = the browser's, so the shared pty is not resized and redrawn.
 * Safety: the server always attaches to ONE shared login shell (the browser terminal uses the same one; a session
 * name is ignored). So it types only when (1) the meta says clients == 1 (nobody else attached) and (2) the screen
 * ends at a "$ " / "# " prompt (not inside tmux, an editor or a running program). Otherwise it types nothing
 * (exit 5 / 6). It clears the input line with Ctrl-U first, never sends Ctrl-C, and does not exit the shell.
 * Messages: client {"type":"raw","data":"..."}; server {"type":"pty_output","b64":"..."}.
 *
 *   commakick <comma_ip> <web_port> <my_ip>
 * Prints "killed N" (exit 0), or a reason (exit 2 connect, 3 handshake, 4 no answer, 5 terminal in use, 6 shell busy).
 * Every step has a timeout; the whole run is limited to 12 s (alarm).
 * Plain POSIX: builds on a desktop host for testing and static for the head unit (arm-linux-gnueabi).
 */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#include <signal.h>
#include <time.h>

static int fd = -1;

static void die(int code, const char *msg)
{
	printf("%s\n", msg);
	fflush(stdout);
	if (fd >= 0)
		close(fd);
	exit(code);
}

static void on_alarm(int s)
{
	(void)s;
	die(4, "timeout");
}

static int wait_read(int ms)
{
	fd_set r;
	struct timeval tv;
	FD_ZERO(&r);
	FD_SET(fd, &r);
	tv.tv_sec = ms / 1000;
	tv.tv_usec = (ms % 1000) * 1000;
	return select(fd + 1, &r, NULL, NULL, &tv);
}

static int send_all(const unsigned char *b, size_t n)
{
	while (n > 0) {
		ssize_t k = send(fd, b, n, 0);
		if (k <= 0)
			return -1;
		b += k;
		n -= (size_t)k;
	}
	return 0;
}

/* one masked client text frame */
static int ws_send_text(const char *s)
{
	unsigned char hdr[14], mask[4] = { 0x37, 0xa1, 0x5c, 0x0e };
	size_t n = strlen(s), h = 0, i;
	unsigned char *buf;
	hdr[h++] = 0x81;
	if (n < 126) {
		hdr[h++] = 0x80 | (unsigned char)n;
	} else {
		hdr[h++] = 0x80 | 126;
		hdr[h++] = (unsigned char)(n >> 8);
		hdr[h++] = (unsigned char)n;
	}
	memcpy(hdr + h, mask, 4);
	h += 4;
	buf = malloc(h + n);
	if (!buf)
		return -1;
	memcpy(buf, hdr, h);
	for (i = 0; i < n; i++)
		buf[h + i] = (unsigned char)s[i] ^ mask[i & 3];
	i = send_all(buf, h + n);
	free(buf);
	return (int)i;
}

static int b64v(int c)
{
	if (c >= 'A' && c <= 'Z') return c - 'A';
	if (c >= 'a' && c <= 'z') return c - 'a' + 26;
	if (c >= '0' && c <= '9') return c - '0' + 52;
	if (c == '+') return 62;
	if (c == '/') return 63;
	return -1;
}

/* decode base64 text from src (stops at '"'), append to out */
static size_t b64dec(const char *src, char *out, size_t cap)
{
	unsigned int acc = 0;
	int bits = 0, v;
	size_t o = 0;
	for (; *src && *src != '"'; src++) {
		v = b64v((unsigned char)*src);
		if (v < 0)
			continue;
		acc = (acc << 6) | (unsigned int)v;
		bits += 6;
		if (bits >= 8) {
			bits -= 8;
			if (o + 1 < cap)
				out[o++] = (char)((acc >> bits) & 0xff);
		}
	}
	out[o] = 0;
	return o;
}

static int clients = -1;
static char marker[48];	/* "DN8K<pid>x<time>=": unique per run, so a replayed old screen can never match */
static size_t mlen;
static unsigned char rbuf[65536];
static size_t rlen;
static char text[32768];
static size_t tlen;

/* pull whole frames out of rbuf; collect pty text; return 1 when the marker line is seen */
static int parse_frames(int *killed)
{
	for (;;) {
		size_t h = 2, plen;
		unsigned char op;
		if (rlen < 2)
			return 0;
		op = rbuf[0] & 0x0f;
		plen = rbuf[1] & 0x7f;
		if (plen == 126) {
			if (rlen < 4) return 0;
			plen = ((size_t)rbuf[2] << 8) | rbuf[3];
			h = 4;
		} else if (plen == 127) {
			if (rlen < 10) return 0;
			plen = ((size_t)rbuf[6] << 24) | ((size_t)rbuf[7] << 16) | ((size_t)rbuf[8] << 8) | rbuf[9];
			h = 10;
		}
		if (rbuf[1] & 0x80)
			h += 4;	/* server frames are not masked; skip a mask if any */
		if (h + plen > sizeof(rbuf))
			die(4, "frame too large");
		if (rlen < h + plen)
			return 0;
		if (op == 0x8) {
			if (getenv("CK_DEBUG"))
				fprintf(stderr, "close frame: code %d %.200s\n", plen >= 2 ? (rbuf[h] << 8 | rbuf[h + 1]) : 0, plen > 2 ? (char *)rbuf + h + 2 : "");
			die(4, "closed by comma");
		}
		if (op == 0x1 && plen > 0) {
			char *js = (char *)rbuf + h, *b;
			unsigned char keep = h + plen < sizeof(rbuf) ? rbuf[h + plen] : 0;
			if (h + plen < sizeof(rbuf))
				rbuf[h + plen] = 0;	/* terminate this frame's JSON for strstr */
			if (getenv("CK_DEBUG"))
				fprintf(stderr, "frame: %.300s\n", js);
			if (strstr(js, "\"type\": \"meta\"") || strstr(js, "\"type\":\"meta\"")) {
				char *c = strstr(js, "\"clients\":");
				if (c) {
					c += 10;
					while (*c == ' ')
						c++;
					clients = atoi(c);
				}
			}
			b = strstr(js, "\"b64\":");	/* Python json: "b64": "..." (space after the colon) */
			if (b) {
				b += 6;
				while (*b == ' ')
					b++;
				if (*b == '"' && tlen < sizeof(text) - 1)
					tlen += b64dec(b + 1, text + tlen, sizeof(text) - tlen);
			}
			if (h + plen < sizeof(rbuf))
				rbuf[h + plen] = keep;
		}
		memmove(rbuf, rbuf + h + plen, rlen - h - plen);
		rlen -= h + plen;
		{
			/* the typed command echoes "DN8KICK=$n"; the answer has a digit after '=' */
			size_t i;
			if (mlen == 0)
				continue;
			for (i = 0; i + mlen + 1 <= tlen; i++) {	/* not strstr: the banner may hold NUL bytes */
				if (memcmp(text + i, marker, mlen) == 0 && text[i + mlen] >= '0' && text[i + mlen] <= '9') {
					*killed = atoi(text + i + mlen);
					return 1;
				}
			}
		}
	}
}

/* does the collected screen text end at a shell prompt ("...$ " or "...# ")? skips ANSI escapes */
static int at_prompt(void)
{
	char clean[4096];
	size_t i, o = 0, start = tlen > 4000 ? tlen - 4000 : 0;
	for (i = start; i < tlen && o < sizeof(clean) - 1; i++) {
		unsigned char ch = (unsigned char)text[i];
		if (ch == 0x1b) {	/* ESC [ ... final byte */
			if (i + 1 < tlen && text[i + 1] == '[') {
				i += 2;
				while (i < tlen && !((unsigned char)text[i] >= 0x40 && (unsigned char)text[i] <= 0x7e))
					i++;
			} else if (i + 1 < tlen && text[i + 1] == ']') {	/* OSC ... BEL */
				while (i < tlen && text[i] != 0x07)
					i++;
			}
			continue;
		}
		if (ch == '\r' || ch == 0)
			continue;
		clean[o++] = (char)ch;
	}
	while (o > 0 && clean[o - 1] == ' ')
		o--;
	return o > 0 && (clean[o - 1] == '$' || clean[o - 1] == '#');
}

int main(int argc, char **argv)
{
	struct sockaddr_in a;
	char req[512], cmd[300], js[400];
	int port, killed = -1, n, fl;
	char hbuf[2048];
	size_t hl = 0;

	if (argc != 4)
		die(1, "usage: commakick <comma_ip> <web_port> <my_ip>");
	signal(SIGALRM, on_alarm);
	signal(SIGPIPE, SIG_IGN);
	alarm(12);
	port = atoi(argv[2]);
	memset(&a, 0, sizeof(a));
	a.sin_family = AF_INET;
	a.sin_port = htons((unsigned short)port);
	if (inet_pton(AF_INET, argv[1], &a.sin_addr) != 1 || inet_addr(argv[3]) == INADDR_NONE)
		die(1, "bad address");
	fd = socket(AF_INET, SOCK_STREAM, 0);
	if (fd < 0)
		die(2, "socket failed");
	fl = fcntl(fd, F_GETFL, 0);
	fcntl(fd, F_SETFL, fl | O_NONBLOCK);
	if (connect(fd, (struct sockaddr *)&a, sizeof(a)) < 0 && errno != EINPROGRESS)
		die(2, "connect failed");
	{
		fd_set w;
		struct timeval tv = { 3, 0 };
		int err = 0;
		socklen_t el = sizeof(err);
		FD_ZERO(&w);
		FD_SET(fd, &w);
		if (select(fd + 1, NULL, &w, NULL, &tv) <= 0)
			die(2, "connect timeout");
		getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &el);
		if (err)
			die(2, "connect refused");
	}
	fcntl(fd, F_SETFL, fl);

	snprintf(req, sizeof(req),
		 "GET /ws/terminal_pty?cols=100&rows=30 HTTP/1.1\r\nHost: %s:%d\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
		 "Sec-WebSocket-Key: ZG44a2ljay1oZWFkdW5pdA==\r\nSec-WebSocket-Version: 13\r\n\r\n", argv[1], port);
	if (send_all((unsigned char *)req, strlen(req)) < 0)
		die(3, "handshake send failed");
	while (hl < sizeof(hbuf) - 1) {
		if (wait_read(3000) <= 0)
			die(3, "handshake timeout");
		n = recv(fd, hbuf + hl, 1, 0);
		if (n <= 0)
			die(3, "handshake closed");
		hl++;
		hbuf[hl] = 0;
		if (hl >= 4 && memcmp(hbuf + hl - 4, "\r\n\r\n", 4) == 0)
			break;
	}
	if (strncmp(hbuf, "HTTP/1.1 101", 12) != 0) {
		char *e = strchr(hbuf, '\r');
		if (e) *e = 0;
		printf("handshake refused: %s\n", hbuf);
		close(fd);
		return 3;
	}

	snprintf(marker, sizeof(marker), "DN8K%ux%lu=", (unsigned)getpid(), (unsigned long)time(NULL));
	snprintf(cmd, sizeof(cmd),
		 "n=$(sudo -n ss -K dst %s sport = :7712 2>/dev/null | tail -n +2 | wc -l); echo %s$n\r", argv[3], marker);
	snprintf(js, sizeof(js), "{\"type\":\"raw\",\"data\":\"%s\"}", cmd);
	/* JSON: the command has no quotes or backslashes except \r, which must be escaped */
	{
		char *p = strchr(js, '\r');
		if (p) {
			memmove(p + 2, p + 1, strlen(p + 1) + 1);
			p[0] = '\\';
			p[1] = 'r';
		}
	}
	/* collect what the terminal shows for 1.5 s (meta + replayed screen), then decide */
	{
		struct timeval t0, t1;
		gettimeofday(&t0, NULL);
		for (;;) {
			long ms;
			gettimeofday(&t1, NULL);
			ms = (t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_usec - t0.tv_usec) / 1000;
			if (ms >= 1500 || wait_read((int)(1500 - ms)) <= 0)
				break;
			n = recv(fd, rbuf + rlen, sizeof(rbuf) - rlen, 0);
			if (n <= 0)
				die(4, "closed before typing");
			rlen += (size_t)n;
			parse_frames(&killed);
		}
	}
	/* type only into an idle shell nobody else is using: never into tmux, an editor or a running program */
	if (clients != 1) {
		printf("skipped: terminal has %d clients\n", clients);
		close(fd);
		return 5;
	}
	if (!at_prompt()) {
		printf("skipped: shell not at a prompt\n");
		close(fd);
		return 6;
	}
	tlen = 0;	/* only look for the answer in what comes after typing */
	mlen = strlen(marker);
	if (ws_send_text("{\"type\":\"raw\",\"data\":\"\\u0015\"}") < 0 || ws_send_text(js) < 0)
		die(4, "send failed");
	while (killed < 0) {
		if (wait_read(8000) <= 0)
			die(4, "no answer");
		n = recv(fd, rbuf + rlen, sizeof(rbuf) - rlen, 0);
		if (n <= 0)
			die(4, "closed before answer");
		rlen += (size_t)n;
		if (parse_frames(&killed))
			break;
	}
	{
		unsigned char cl[6] = { 0x88, 0x80, 0, 0, 0, 0 };
		send_all(cl, sizeof(cl));
	}
	close(fd);
	printf("killed %d\n", killed);
	return 0;
}
