#!/system/bin/sh
# dn8.bridge / remote 서비스 (개발용, 개발 완료 후 서비스에서 뺌).
# 브리지 서비스가 적어 둔 wlan0 IP(상태 파일)에만 2323을 연다. 토큰은 /data/nemesis/wifi/remote.token(고정, SSD로 넣음).
# 설정 remote=0이거나 토큰·IP가 없으면 열지 않고 기다린다. 끝나지 않는다(mode=restart 5회 제한 보호).
. /data/nemesis/apps/dn8.bridge/lib/common.sh

RSH=$P/bin/rsh.sh
blog "start pid $$"
CUR=
stop_listener() { pidfile_kill $C/rsh.pid tcpsvd; [ -n "$CUR" ] && blog "listener stopped ($1)"; CUR=; }

while :; do
  cfg_load
  IPN=$(state_get ip)
  if [ "$REMOTE" != 1 ]; then stop_listener "remote=0"; sleep 10; continue; fi
  if [ ! -s $W/remote.token ]; then stop_listener "no token"; sleep 10; continue; fi
  if [ -z "$IPN" ] || [ ! -e /sys/class/net/wlan0 ]; then stop_listener "no wlan0 ip"; sleep 10; continue; fi
  if [ "$IPN" != "$CUR" ] || ! pidfile_alive $C/rsh.pid tcpsvd; then
    pidfile_kill $C/rsh.pid tcpsvd
    $BB tcpsvd -E $IPN 2323 /system/bin/sh $RSH > /dev/null 2>&1 &
    echo "$! $(bootid)" > $C/rsh.pid
    sleep 1
    if pidfile_alive $C/rsh.pid tcpsvd; then CUR=$IPN; blog "listening on $IPN:2323"; toast_once remote "원격 셸 켜짐 $IPN:2323"
    else CUR=; blog "tcpsvd failed on $IPN"; fi
  fi
  sleep 10
done
