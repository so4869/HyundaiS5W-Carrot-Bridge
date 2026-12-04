#!/usr/bin/env python3
"""PC -> 헤드유닛 원격 셸 (핫스팟 안에서만). 주소와 토큰은 이 폴더의 local.conf(깃에 안 들어감).
  hu.py '<명령>'                  헤드유닛에서 명령 실행, 출력 보기
  hu.py get <헤드유닛경로> <PC경로>    파일 가져오기
  hu.py put <PC경로> <헤드유닛경로>    파일 넣기
  hu.py sh                        대화형 셸(끝내려면 exit 또는 Ctrl+D)
HU, PORT 환경변수가 있으면 local.conf보다 먼저 쓴다(포트 기본 2323)."""
import os, socket, sys, threading
def conf():
    d = {}; p = os.path.join(os.path.dirname(os.path.abspath(__file__)), "local.conf")
    if os.path.exists(p):
        for l in open(p, encoding="utf-8"):
            if "=" in l and not l.startswith("#"): k, v = l.split("=", 1); d[k.strip()] = v.strip()
    return d
C = conf()
HU = os.environ.get("HU") or C.get("HU"); PORT = int(os.environ.get("PORT") or C.get("PORT") or "2323"); TOK = C.get("TOKEN")
if not HU or not TOK: sys.exit("tools/local.conf에 HU=<헤드유닛 주소>, TOKEN=<원격 셸 토큰>을 적으세요(local.conf.example 참고)")

def session(first, body=None, out=sys.stdout.buffer, interactive=False):
    s = socket.create_connection((HU, PORT), timeout=10)
    s.settimeout(None)
    s.sendall((TOK + "\n" + first + "\n").encode())
    if interactive:
        def pump():
            for line in sys.stdin.buffer:
                s.sendall(line)
            s.shutdown(socket.SHUT_WR)
        threading.Thread(target=pump, daemon=True).start()
    else:
        if body is not None:
            with open(body, "rb") as f:
                while True:
                    b = f.read(65536)
                    if not b: break
                    s.sendall(b)
        s.shutdown(socket.SHUT_WR)
    n = 0
    while True:
        b = s.recv(65536)
        if not b: break
        out.write(b); out.flush(); n += len(b)
    s.close()
    return n

if len(sys.argv) < 2: print(__doc__); sys.exit(1)
cmd = sys.argv[1]
if cmd == "get":
    with open(sys.argv[3], "wb") as f: n = session("GET " + sys.argv[2], out=f)
    print(f"got {n} bytes -> {sys.argv[3]}")
elif cmd == "put":
    session("PUT " + sys.argv[3], body=sys.argv[2]); print(f"sent {sys.argv[2]} -> {sys.argv[3]}")
elif cmd == "sh":
    session("SH", interactive=True)
else:
    session(" ".join(sys.argv[1:]))
