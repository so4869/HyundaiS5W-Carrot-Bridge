#!/system/bin/sh
# 원격으로 dn8.bridge 업데이트(설치된 서비스 위에). 지우지 않게 표시를 두고 install --update.
# 표시: /dev/.dn8-updating(그때 uptime, 0.2.2부터) + /data/nemesis/dn8.updating(0.2.1의 preuninstall용, 옮겨가는 동안만).
# 출력: /data/local/tmp/dn8-update.log. 원격 셸이 잠깐 끊길 수 있어 setsid로 띄운다.
export PATH=/sbin:/vendor/bin:/system/sbin:/system/bin:/system/xbin
BB=/system/bin/busybox
L=/data/local/tmp/dn8-update.log
{
echo "== $($BB date)"
read _u _r < /proc/uptime; echo ${_u%%.*} > /dev/.dn8-updating
touch /data/nemesis/dn8.updating
nemesis install --update /data/local/tmp/dn8.bridge.zip
echo "install rc=$?"
rm -f /dev/.dn8-updating /data/nemesis/dn8.updating
sleep 3
nemesis service list
} > $L 2>&1
