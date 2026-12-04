#!/system/bin/sh
# 원격으로 서비스 설치: USB 스크립트가 띄운 동글 관리(dg-loop)를 멈추고 dn8.bridge 서비스를 설치한다.
# PC 접속이 끊기지 않게 기존 원격 셸(tcpsvd)은 그대로 둔다(서비스의 원격 셸은 그게 꺼지면 이어받음).
export PATH=/sbin:/vendor/bin:/system/sbin:/system/bin:/system/xbin
BB=/system/bin/busybox
L=/data/local/tmp/dn8-install.log
{
echo "== $($BB date)"
RP=$($BB cat /dev/.dgtest-running 2>/dev/null); [ -n "$RP" ] && kill $RP 2>/dev/null && echo "stopped dg-loop $RP"
set -- $($BB cat /data/nemesis/wifi/wpa.pid 2>/dev/null); [ -n "$1" ] && kill $1 2>/dev/null && echo "stopped old wpa_supplicant $1"
$BB killall udhcpc 2>/dev/null && echo "stopped old udhcpc"
sleep 2
nemesis install /data/local/tmp/dn8.bridge.zip
echo "install rc=$?"
sleep 3
nemesis service list
} > $L 2>&1
