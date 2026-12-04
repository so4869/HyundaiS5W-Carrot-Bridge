#!/usr/bin/env python3
"""주행 중 PC에서 원격 셸로 지켜보고 그때그때 가져오기 (2026-11-30, 시험용, v2 촘촘하게).
  python3 -I tools/live_watch.py <PC 결과 폴더> [확인 주기 초(기본 5)] [가져오기 주기 초(기본 30)]
확인(5초): 헤드유닛 응답 왕복 시간, USB 변화 횟수, 서비스 상태 → live.log. 응답이 없으면 unreach로 기록(동글·허브 끊김 시각).
USB 변화가 늘면 곧바로: dmesg 꼬리·서비스 상태·마운트·USB 장치 목록·io 꼬리를 evt-N/에 저장하고 'EVENT N'을 찍은 뒤 전부 이어받는다.
가져오기(30초): 자라는 파일은 늘어난 만큼만 덧붙여 가져온다(dd로 이어받기).
  SSD drive-log 현재 세션의 logcat 조각 전부(쓰는 중인 조각 포함), 0-info
  usbwatch의 events/dmesg/io/logcat, shadow의 out/dbg/cpu (limit_stat·info·awk.rc·state는 통째로)
다 쓴 조각(chunks-done)은 헤드유닛 크기와 맞춰 보고, 다르면 통째로 다시 받는다.
가져올 때마다 시각·바이트를 pulls.log에 남긴다(끊김이 가져오기와 겹쳤는지 나중에 보려고).
내부 저장소 기록(/data/nemesis/drivelog/live/ 아래)의 다 쓴 조각은 md5가 같으면 헤드유닛에서 지운다. SSD 기록은 지우지 않는다."""
import hashlib, os, subprocess, sys, time
HU = os.path.join(os.path.dirname(os.path.abspath(__file__)), "hu.py")
OUT = sys.argv[1]; os.makedirs(OUT, exist_ok=True)
PROBE_S = float(sys.argv[2]) if len(sys.argv) > 2 else 5
PULL_S = float(sys.argv[3]) if len(sys.argv) > 3 else 30
BB = "/system/bin/busybox"
DELPFX = os.environ.get("DELPFX", "/data/nemesis/drivelog/live/")   # 이 아래 다 쓴 조각은 받은 뒤 지움("" = 안 지움)

def log(f, s):
    with open(os.path.join(OUT, f), "a") as fh: fh.write(time.strftime("%H:%M:%S ") + s + "\n")

def raw(cmd, timeout=60):
    try:
        r = subprocess.run([sys.executable, "-I", HU, cmd], capture_output=True, timeout=timeout)
        return r.stdout if r.returncode == 0 else None
    except Exception:
        return None

def sh(cmd, timeout=30):
    b = raw(cmd, timeout); return None if b is None else b.decode("utf-8", "replace")

def append(remote, local):
    """remote의 늘어난 부분만 local에 덧붙인다. 반환: 새 바이트 수(None = 실패)."""
    os.makedirs(os.path.dirname(local), exist_ok=True)
    off = os.path.getsize(local) if os.path.exists(local) else 0
    blk = off // 4096
    t = time.time()
    b = raw(f"{BB} dd if={remote} bs=4096 skip={blk} 2>/dev/null", timeout=300)
    if b is None: log("pulls.log", f"FAIL {remote}"); return None
    b = b[off - blk * 4096:]
    if b:
        with open(local, "ab") as fh: fh.write(b)
        log("pulls.log", f"+{len(b)} {remote} -> {off + len(b)} {time.time()-t:.1f}s")
    return len(b)

def whole(remote, local):
    os.makedirs(os.path.dirname(local), exist_ok=True)
    b = raw(f"cat {remote} 2>/dev/null")
    if b is not None: open(local, "wb").write(b)

PROBE = (f"BB={BB}; read u x < /proc/uptime; echo up=$u; "
         "W=$($BB cat /data/nemesis/dn8/usbwatch/current 2>/dev/null); echo uw=$W; echo uwn=$($BB cat $W/count 2>/dev/null); "
         "O=$($BB cat /data/nemesis/drivelog/current 2>/dev/null); echo dl=$O; "
         "S=$($BB cat /data/local/tmp/dn8shadow/current 2>/dev/null); echo sd=$S; "
         "echo st=$($BB grep -E '^(fault|bound_uptime|replugs|comma|link)' /data/nemesis/dn8/state 2>/dev/null | $BB tr '\\n' ' ')")

last_n = None; last_pull = 0; down_since = None
while True:
    t = time.time(); r = sh(PROBE); rtt = time.time() - t
    if r is None:
        if down_since is None: down_since = time.time(); print(time.strftime("%H:%M:%S UNREACH"), flush=True)
        log("live.log", f"unreach ({rtt:.1f}s, down {time.time()-down_since:.0f}s)")
        time.sleep(max(1, PROBE_S - (time.time() - t))); continue
    if down_since is not None:
        log("live.log", f"back after {time.time()-down_since:.0f}s"); print(time.strftime("%H:%M:%S ") + f"BACK after {time.time()-down_since:.0f}s", flush=True); down_since = None
    kv = {}
    for line in r.splitlines():
        if "=" in line: k, v = line.split("=", 1); kv[k] = v.strip()
    log("live.log", f"rtt {rtt:.2f}s up={kv.get('up','')} uwn={kv.get('uwn','')} st={kv.get('st','')}")
    n = kv.get("uwn", "")
    if last_n is not None and n.isdigit() and last_n.isdigit() and int(n) > int(last_n):
        e = os.path.join(OUT, f"evt-{n}"); os.makedirs(e, exist_ok=True)
        snap = sh(f"BB={BB}; echo up=$(cat /proc/uptime); dmesg | $BB tail -150; echo ===; cat /data/nemesis/dn8/state; echo ===; "
                  "$BB grep -E 'vfat|media_rw' /proc/mounts; echo ===; ls /sys/bus/usb/devices; echo ===; $BB tail -20 " + kv.get("uw", "/x") + "/io.txt")
        open(os.path.join(e, "snap.txt"), "w").write(snap or "(no answer)\n")
        print(time.strftime("%H:%M:%S ") + f"EVENT {n}", flush=True)
        last_pull = 0   # 곧바로 전부 이어받기
    if n: last_n = n
    if time.time() - last_pull >= PULL_S:
        last_pull = time.time()
        dl = kv.get("dl")
        if dl:
            loc = os.path.join(OUT, "drivelog", os.path.basename(dl))
            ls = sh(f"BB={BB}; for f in {dl}/logcat-*.txt {dl}/0-info.txt; do [ -f $f ] && echo \"$($BB wc -c < $f) $f\"; done; echo ==; cat {dl}/chunks-done 2>/dev/null")
            if ls:
                top, _, done = ls.partition("==")
                done = set(x.strip() for x in done.split())
                for line in top.splitlines():
                    p = line.split(" ", 1)
                    if len(p) != 2 or not p[0].isdigit(): continue
                    sz, path = int(p[0]), p[1].strip(); lp = os.path.join(loc, os.path.basename(path))
                    if path.endswith("0-info.txt"): whole(path, lp); continue
                    have = os.path.getsize(lp) if os.path.exists(lp) else 0
                    if have > sz:
                        os.remove(lp); have = 0; log("pulls.log", f"RESET {path} local>{sz}")
                    if have < sz: append(path, lp)
                    if path in done and os.path.exists(lp) and os.path.getsize(lp) != sz:
                        log("pulls.log", f"MISMATCH {path} have {os.path.getsize(lp)} want {sz}, refetch"); os.remove(lp); append(path, lp)
                    # 내부 저장소 기록(DELPFX 아래)만: 다 쓴 조각이 md5까지 같으면 헤드유닛에서 지운다
                    if DELPFX and path.startswith(DELPFX) and path in done and os.path.exists(lp) and os.path.getsize(lp) == sz:
                        rm5 = (sh(f"{BB} md5sum {path}") or "").split(" ")[0]
                        lm5 = hashlib.md5(open(lp, "rb").read()).hexdigest()
                        if rm5 == lm5:
                            sh(f"rm {path}"); log("pulls.log", f"deleted {path} md5 {lm5}")
                        else:
                            log("pulls.log", f"MD5 {path} remote {rm5} local {lm5}, refetch"); os.remove(lp); append(path, lp)
        uw = kv.get("uw")
        if uw:
            for f in ("events.txt", "dmesg.txt", "io.txt", "logcat.txt"):
                append(uw + "/" + f, os.path.join(OUT, "usbwatch", os.path.basename(uw), f))
        sd = kv.get("sd")
        if sd:
            for f in ("out.txt", "dbg.txt", "cpu.txt"):
                append(sd + "/" + f, os.path.join(OUT, "shadow", os.path.basename(sd), f))
            for f in ("limit_stat", "info.txt", "awk.rc"):
                whole(sd + "/" + f, os.path.join(OUT, "shadow", os.path.basename(sd), f))
        whole("/data/nemesis/dn8/state", os.path.join(OUT, "state", time.strftime("%H%M%S")))
    time.sleep(max(1, PROBE_S - (time.time() - t)))
