#!/system/bin/sh
# 원격 셸을 손으로 한 번 띄운다(Manager에서 Launch, 또는 USB 수동 실행판에서 부름). 시간 제한 없음(시동을 끄면 사라짐).
# 브리지 서비스가 잡아 둔 wlan0 IP에만 연다.
. /data/nemesis/apps/dn8.bridge/lib/common.sh
IPN=$(state_get ip)
[ -n "$IPN" ] || { toast "원격 셸: 동글 IP가 아직 없음"; exit 1; }
[ -s $W/remote.token ] || { toast "원격 셸: 토큰 없음 (SSD의 remote.token)"; exit 1; }
pidfile_alive $C/rsh.pid tcpsvd && { toast "원격 셸이 이미 켜져 있음 $IPN:2323"; exit 0; }
$BB setsid $BB tcpsvd -E $IPN 2323 /system/bin/sh $P/bin/rsh.sh > /dev/null 2>&1 &
echo "$! $(bootid)" > $C/rsh.pid
toast "원격 셸 켜짐 $IPN:2323"
exit 0
