/* Test-only fake of wpa_supplicant's control socket: fake_wpa <dir> <mode> <logfile>
 * mode: ok (PING->PONG, DISCONNECT/RECONNECT->OK), silent (never answer), bad (answers "FAIL"),
 *       event (sends an unsolicited "<3>CTRL-EVENT" first, then the normal answer). Logs each command received. */
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
int main(int c, char **v) {
  if (c != 4) return 2;
  struct sockaddr_un a = {0}, from;
  a.sun_family = AF_UNIX;
  snprintf(a.sun_path, sizeof(a.sun_path), "%s/wlan0", v[1]);
  unlink(a.sun_path);
  int s = socket(AF_UNIX, SOCK_DGRAM, 0);
  if (bind(s, (struct sockaddr *)&a, sizeof(a)) < 0) { perror("bind"); return 1; }
  char b[256];
  for (;;) {
    socklen_t fl = sizeof(from);
    ssize_t n = recvfrom(s, b, sizeof(b) - 1, 0, (struct sockaddr *)&from, &fl);
    if (n < 0) continue;
    b[n] = 0;
    FILE *f = fopen(v[3], "a"); if (f) { fprintf(f, "%s from %s\n", b, from.sun_path); fclose(f); }
    const char *r = !strcmp(b, "PING") ? "PONG\n" : "OK\n";
    if (!strcmp(v[2], "silent")) continue;
    if (!strcmp(v[2], "bad")) r = "FAIL\n";
    if (!strcmp(v[2], "event")) sendto(s, "<3>CTRL-EVENT-SCAN-STARTED ", 27, 0, (struct sockaddr *)&from, fl);
    sendto(s, r, strlen(r), 0, (struct sockaddr *)&from, fl);
  }
}
