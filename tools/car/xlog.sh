#!/system/bin/sh
# 상세 주행 기록 추가분(원격으로 띄움). 지금 기록 폴더(/data/nemesis/drivelog/current)에 함께 쌓여 "예"/원격 수거 때 같이 온다.
# 기본 기록(logcat 전체, 5분 조각)은 USB 스크립트가 이미 한다. 여기서는 그 밖에 나중 설계(7714 경로 전송 등)에 쓸 것:
#   - logcat events 버퍼(앱·시스템 이벤트)               → xlog-events.txt (5분마다 조각, bzip2)
#   - 위치(dumpsys location: GPS·네트워크 위치)         → xlog-location.txt (10초마다)
#   - 내비가 쓰는 경로·안내 관련 파일 목록과 바뀐 시각   → xlog-navifiles.txt (1분마다, 이름·크기·시각만)
#   - 브리지 서비스 상태·보낸 줄 수, 핫스팟 신호         → xlog-link.txt (10초마다)
# 끝: 기록 폴더가 끝나면(done) 스스로 멈춘다. 다시 띄우면 새 기록 폴더에 이어서 쓴다.
export PATH=/sbin:/vendor/bin:/system/sbin:/system/bin:/system/xbin
BB=/system/bin/busybox
D=/data/nemesis/drivelog
O=$($BB cat $D/current)
[ -d "$O" ] || exit 1
echo $$ > /dev/.dn8-xlog.pid
cd /

# events 버퍼: 5분 조각
( logcat -v threadtime -b events 2>/dev/null & echo $! > /dev/.dn8-xlog-ev.pid; wait ) | $BB awk -v O=$O '
  { if ($1 ~ /^[0-9][0-9]-[0-9][0-9]$/) { k = substr($2, 1, 2) * 12 + int(substr($2, 4, 2) / 5); if (k != cur) { if (f != "") close(f); cur = k; n++; f = sprintf("%s/xlog-events-%03d.txt", O, n) } }
    if (f == "") f = O "/xlog-events-000.txt"
    print >> f; fflush(f) }' &

n=0
while [ -d "$O" ] && [ ! -f "$O/done" ]; do
  TS=$($BB date '+%H:%M:%S')
  { echo "== $TS"; dumpsys location 2>/dev/null | $BB grep -E 'Location\[(gps|network|fused|passive) ' | $BB head -6; } >> $O/xlog-location.txt
  { echo "$TS $($BB cat /data/nemesis/dn8/state 2>/dev/null | $BB tr '\n' ' ') sent=$($BB cat /data/nemesis/dn8/sent 2>/dev/null) oper=$($BB cat /sys/class/net/wlan0/operstate 2>/dev/null) q=$($BB awk '/wlan0/ { print $3, $4; exit }' /proc/net/wireless) rx=$($BB cat /sys/class/net/wlan0/statistics/rx_bytes 2>/dev/null) tx=$($BB cat /sys/class/net/wlan0/statistics/tx_bytes 2>/dev/null)"; } >> $O/xlog-link.txt
  if [ $((n % 6)) = 0 ]; then
    # 1분 사이에 바뀐 내비 파일(이름·크기·시각만). busybox 1.8.1에는 -mmin이 없을 수 있어 기준 파일(-newer)로 본다.
    [ -f /dev/.dn8-xlog-ref ] && { echo "== $TS"; for d in /storage/navi2 /data/data/com.hkmc.navi /data/navi; do [ -d $d ] && $BB find $d -type f -newer /dev/.dn8-xlog-ref 2>/dev/null | $BB head -40 | while read f; do $BB ls -l "$f"; done; done; } >> $O/xlog-navifiles.txt 2>&1
    touch /dev/.dn8-xlog-ref
  fi
  # 끝난 events 조각 압축(가장 최근 것은 두고)
  if [ $((n % 30)) = 0 ]; then
    last=$(ls $O/xlog-events-*.txt 2>/dev/null | $BB tail -1)
    for f in $O/xlog-events-*.txt; do
      [ -f "$f" ] && [ "$f" != "$last" ] || continue
      $BB bzip2 -c "$f" > "$f.bz2" 2>/dev/null && $BB bunzip2 -c "$f.bz2" 2>/dev/null | $BB cmp -s - "$f" && rm -f "$f" || rm -f "$f.bz2"
    done
  fi
  n=$((n+1)); sleep 10
done
kill $($BB cat /dev/.dn8-xlog-ev.pid 2>/dev/null) 2>/dev/null
rm -f /dev/.dn8-xlog.pid
exit 0
