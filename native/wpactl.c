/*
 * wpactl (2026-12-02, dn8.bridge 0.4.0): the unit has no wpa_cli (known since 11-28: no wpa_cli/iw/iwlist).
 * Sends ONE command to wpa_supplicant's control socket and reports only whether the expected answer came.
 *
 *   wpactl <ctrl_dir> <ifname> PING|DISCONNECT|RECONNECT
 *
 * Conditions (12-02):
 * 1. Only PING, DISCONNECT, RECONNECT. Anything else: exit 2, nothing sent. Commands whose reply could carry the
 *    hotspot name (STATUS, LIST_NETWORKS, ...) cannot be sent. The reply itself is never printed or kept:
 *    output is one word, "PONG"/"OK" (expected answer) or "FAIL <reason>".
 * 2. 2 s limit per command (poll), plus alarm(3) as a hard stop. No answer: exit 1. Never blocks the caller.
 * 3. The control socket is datagram: we bind our own reply socket <ctrl_dir>/dn8wc-<pid>, owned like ctrl_dir
 *    (so wpa_supplicant can write to it even with lowered privileges), and unlink it on every exit path.
 *    At start, leftover dn8wc-<pid> sockets whose pid is gone are removed. Nothing else in ctrl_dir is opened,
 *    created or removed (only lstat on names with our prefix, and connect to <ctrl_dir>/<ifname>).
 * Exit: 0 expected answer, 1 no/other answer or socket error, 2 usage.
 */
#define _FILE_OFFSET_BITS 64 /* readdir must not fail with EOVERFLOW on 64-bit directory cookies */
#include <dirent.h>
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <unistd.h>

#define PREFIX "dn8wc-"

static char me[sizeof(((struct sockaddr_un *)0)->sun_path)];
static volatile sig_atomic_t bound;

static void cleanup(void) { if (bound) { unlink(me); bound = 0; } }
static void on_sig(int s) { (void)s; if (bound) unlink(me); _exit(1); }

static void sweep(const char *dir) {
  DIR *d = opendir(dir);
  struct dirent *e;
  char p[sizeof(me)];
  struct stat st;
  if (!d) return;
  while ((e = readdir(d)) != NULL) {
    if (strncmp(e->d_name, PREFIX, sizeof(PREFIX) - 1) != 0) continue;
    char *end;
    long pid = strtol(e->d_name + sizeof(PREFIX) - 1, &end, 10);
    if (*end || pid <= 0) continue;
    if (kill((pid_t)pid, 0) == 0 || errno == EPERM) continue; /* still running */
    if ((size_t)snprintf(p, sizeof(p), "%s/%s", dir, e->d_name) >= sizeof(p)) continue;
    if (lstat(p, &st) == 0 && S_ISSOCK(st.st_mode)) unlink(p);
  }
  closedir(d);
}

int main(int argc, char **argv) {
  const char *want;
  if (argc != 4) { fprintf(stderr, "usage: wpactl <ctrl_dir> <ifname> PING|DISCONNECT|RECONNECT\n"); return 2; }
  const char *dir = argv[1], *ifn = argv[2], *cmd = argv[3];
  if (!strcmp(cmd, "PING")) want = "PONG";
  else if (!strcmp(cmd, "DISCONNECT") || !strcmp(cmd, "RECONNECT")) want = "OK";
  else { fprintf(stderr, "wpactl: command not allowed\n"); return 2; }
  if (strchr(ifn, '/') || !*ifn) { fprintf(stderr, "wpactl: bad ifname\n"); return 2; }

  signal(SIGALRM, on_sig); signal(SIGTERM, on_sig); signal(SIGINT, on_sig); signal(SIGHUP, on_sig);
  signal(SIGPIPE, SIG_IGN);
  alarm(3);

  struct sockaddr_un dst, src;
  memset(&dst, 0, sizeof(dst)); memset(&src, 0, sizeof(src));
  dst.sun_family = src.sun_family = AF_UNIX;
  if ((size_t)snprintf(dst.sun_path, sizeof(dst.sun_path), "%s/%s", dir, ifn) >= sizeof(dst.sun_path) ||
      (size_t)snprintf(me, sizeof(me), "%s/" PREFIX "%d", dir, (int)getpid()) >= sizeof(me)) {
    puts("FAIL path"); return 1;
  }
  strcpy(src.sun_path, me);

  sweep(dir);
  int s = socket(AF_UNIX, SOCK_DGRAM, 0);
  if (s < 0) { puts("FAIL socket"); return 1; }
  unlink(me); /* our own pid's name only */
  if (bind(s, (struct sockaddr *)&src, sizeof(src)) < 0) { puts("FAIL bind"); return 1; }
  bound = 1;
  atexit(cleanup);
  struct stat ds;
  if (stat(dir, &ds) == 0) { if (chown(me, ds.st_uid, ds.st_gid) != 0) { /* not root: keep ours */ } }
  chmod(me, 0770);
  if (connect(s, (struct sockaddr *)&dst, sizeof(dst)) < 0) { puts("FAIL connect"); return 1; }
  if (send(s, cmd, strlen(cmd), 0) < 0) { puts("FAIL send"); return 1; }

  char buf[4096];
  for (;;) {
    struct pollfd pf = { s, POLLIN, 0 };
    int r = poll(&pf, 1, 2000);
    if (r <= 0) { puts("FAIL timeout"); return 1; }
    ssize_t n = recv(s, buf, sizeof(buf) - 1, 0);
    if (n < 0) { puts("FAIL recv"); return 1; }
    buf[n] = 0;
    if (buf[0] == '<') continue; /* unsolicited event (only if attached; we never attach) */
    while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r')) buf[--n] = 0;
    if (!strcmp(buf, want)) { puts(want); return 0; }
    puts("FAIL reply"); /* content not printed */
    return 1;
  }
}
