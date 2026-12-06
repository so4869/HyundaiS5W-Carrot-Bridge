#!/system/bin/sh
# 패키지를 지울 때: 우리 프로세스 정리, 드라이버 내리기 시도, usbfs 가드 폴더·상태 폴더(/data/nemesis/dn8, 그 안의 공공데이터 칸 파일 tiles 포함) 삭제. 설정 tiles=가 다른 곳(USB 메모리 등)을 가리키면 그 폴더는 건드리지 않는다. 핫스팟 정보(/data/nemesis/wifi)는 남긴다.
export PATH=/sbin:/vendor/bin:/system/sbin:/system/bin:/system/xbin
BB=/system/bin/busybox
C=/data/nemesis/dn8
# 0.4.0: 동글 AP(hostapd·dnsmasq)와 그 길(우리 체인·ip rule·표 177)을 걷는다. 업데이트 때도(N3): 새 서비스가 다시 띄운다
bid=$($BB cat /proc/sys/kernel/random/boot_id 2>/dev/null)
for f in hostapd.pid dnsmasq.pid; do
  [ -f $C/$f ] || continue
  set -- $($BB cat $C/$f); [ "$2" = "$bid" ] && kill $1 2>/dev/null
done
for p in $($BB grep -s -l -E "[h]ostapd|[d]nsmasq" /proc/[0-9]*/cmdline 2>/dev/null | $BB cut -d/ -f3); do
  case "$($BB tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)" in *hostapd*$C/hostapd.conf*|*hostapd*dn8ap.conf*|*dnsmasq*--interface=kpp0*) kill $p 2>/dev/null ;; esac
done
_jd() { while iptables "$@" 2>/dev/null; do :; done; }
for _x in "nat dn8_pre PREROUTING" "nat dn8_post POSTROUTING" "filter dn8_in INPUT" "filter dn8_fwd FORWARD"; do
  set -- $_x; _jd -t $1 -D $3 -j $2; iptables -t $1 -F $2 2>/dev/null; iptables -t $1 -X $2 2>/dev/null
done
ip rule del pref 98 2>/dev/null; ip route flush table 177 2>/dev/null
[ -f /dev/.dn8-ap-fwd0 ] && cat /dev/.dn8-ap-fwd0 > /proc/sys/net/ipv4/ip_forward
$BB ifconfig kpp0 down 2>/dev/null
rm -f /dev/.dn8-ap /dev/.dn8-ap-dnat /dev/.dn8-ap-fwd0 /dev/.dn8ap.leases /dev/.dn8ap.in /dev/.dn8-hostapd.log $C/hostapd.conf $C/ap.sig $C/ap.trying $C/ap.owner /data/misc/wifi/dn8ap.conf
# 업데이트(install --update) 중에는 아무것도 지우지 않는다. update.sh가 /dev/.dn8-updating에 그때 uptime(초)을 적고
# postinstall이 지운다. /dev는 재부팅하면 비고, 10분 넘은 표시는 무시한다(업데이트가 중간에 죽어 남은 경우, 11-30).
if [ -f /dev/.dn8-updating ]; then
  _t=$($BB cat /dev/.dn8-updating 2>/dev/null); read _u _r < /proc/uptime; _u=${_u%%.*}
  case "$_t" in ''|*[!0-9]*) _t=-1 ;; esac
  [ $_t -ge 0 ] && [ $_t -le $_u ] && [ $(( _u - _t )) -lt 600 ] && exit 0
fi
# drivelog 서비스의 기록기(split, 0.3.3부터 logcat pid는 따로 .lc에). pid는 /dev에
for f in /dev/.dn8-drivelog.lc /dev/.dn8-drivelog.pid; do [ -f $f ] && kill $($BB cat $f) 2>/dev/null; done
for f in bl.pid pipe.pid wpa.pid udhcpc.pid rsh.pid lk.pid; do
  [ -f $C/$f ] || continue
  set -- $($BB cat $C/$f); [ "$2" = "$bid" ] && kill $1 2>/dev/null
done
# 0.3.3: killall udhcpc는 이름이 busybox라 안 맞았다. 우리 udhcpc(-i wlan0, 우리 dhcp.sh)를 명령줄로 골라 끝낸다
for p in $($BB grep -s -l "[u]dhcpc" /proc/[0-9]*/cmdline 2>/dev/null | $BB cut -d/ -f3); do
  case "$($BB tr '\0' ' ' < /proc/$p/cmdline 2>/dev/null)" in *udhcpc*"-i wlan0"*"/data/nemesis/wifi/dhcp.sh"*) kill $p 2>/dev/null ;; esac
done
sleep 1
rmmod 88x2bu 2>/dev/null || am broadcast -a com.hkmc.intent.action.TOAST -e com.hkmc.intent.extra.TOAST_MESSAGE "동글 드라이버는 재부팅하면 사라짐" --ez com.hkmc.intent.extra.TOAST_POPUPSHOWING true >/dev/null 2>&1
for d in /dev/bus/usb/*/*; do [ -d "$d" ] && rmdir "$d" 2>/dev/null; done
rm -rf $C
exit 0
