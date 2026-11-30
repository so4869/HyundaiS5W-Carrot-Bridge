#!/system/bin/sh
# dn8.bridge / limit 서비스: 순정 내비 위치(CoNA POS_15) + 공공 표준노드링크 칸 파일(/data/nemesis/dn8/tiles)
#   → 도로 제한속도를 1초마다 `log -t dn8limit <값>`으로 남긴다. 브리지(bridge.awk v0.5)는 내비 값이 0일 때만 이 값을 쓴다.
# 동글·핫스팟과 상관없이 돈다(콤마가 없어도 됨). 끄기: 설정 fill=0. 칸 폴더가 없으면 기다린다.
# 통계(초·달린 초·채운 초·60 넘은 초)는 /data/nemesis/dn8/limit_stat 에 1분마다, 지난 실행들은 limit_stat.log 에(11-30).
. /data/nemesis/apps/dn8.bridge/lib/common.sh
AWK=$P/bin/limit.awk
T=$C/tiles

lk_stop() { pidfile_kill $C/lk.pid logcat; }
# 살아 있음 = logcat과 그 awk가 둘 다 있음(log 고리만 남은 건 아님, 11-30). awk는 명령줄의 MARK로 찾는다
# ([d]로 써서 찾는 grep 자신은 안 걸리게). 서비스가 다시 떠서 MK를 모르면 logcat만 보고, 다음 재시작부터 둘 다 본다.
lk_alive() {
  pidfile_alive $C/lk.pid logcat || return 1
  [ -z "$MK" ] && return 0
  # -s 필수: 훑는 사이 사라진 프로세스(매초 뜨는 log 등)가 있으면 grep이 찾고도 rc=2를 내서(차에서 60번 중 2번)
  # 멀쩡한 조회를 5분마다 다시 띄웠다(11-30 출근길 12번). 출력이 있는지로 본다.
  [ -n "$($BB grep -s -l "MARK=[d]${MK#d}" /proc/[0-9]*/cmdline 2>/dev/null)" ]
}
lk_start() {
  # 지난 실행의 통계를 기록에 덧붙인다(실행마다 날짜를 붙여)
  [ -s $C/limit_stat ] && { echo "$($BB date '+%m-%d %H:%M') $($BB cat $C/limit_stat)" >> $C/limit_stat.log; rm -f $C/limit_stat; }
  MK=dn8lmark-$$-$(up); /system/bin/log -t dn8lmark $MK
  ( logcat -v threadtime -s CoNA dn8lmark 2>/dev/null & echo "$! $(bootid)" > $C/lk.pid; wait ) \
    | { $BB awk -v MARK=$MK -v TILES=$T -v STATFILE=$C/limit_stat -f $AWK; echo "$? $(up)" > $C/lk_awk.rc; } \
    | while read v; do /system/bin/log -t dn8limit "$v"; done &
}

boot_wait
LASTLOG=; MK=; NRESTART=0
say() { [ "$1" != "$LASTLOG" ] && { blog "$1"; LASTLOG=$1; }; state_set limit "$2"; }
while :; do
  cfg_load
  if [ "$ENABLED" != 1 ] || [ "$FILL" != 1 ]; then say "fill off in config" off; lk_stop; sleep 60; continue; fi
  if [ -z "$($BB ls $T 2>/dev/null)" ]; then say "no tiles in $T -> waiting" no-tiles; lk_stop; sleep 60; continue; fi
  if ! lk_alive; then
    [ "$LASTLOG" = "lookup running" ] && { blog "lookup ended (awk rc $($BB cat $C/lk_awk.rc 2>/dev/null || echo running)) -> restarting"; NRESTART=$((NRESTART + 1)); state_set limit_restarts $NRESTART; }
    $BB rm -f $C/lk_awk.rc
    lk_stop; lk_start; sleep 2
    lk_alive && say "lookup running" running || say "lookup failed to start" failed
  elif [ "$LASTLOG" != "lookup running" ]; then
    say "lookup running" running
  fi
  sleep 10
done
