#!/system/bin/sh
# dn8.bridge / bridge 서비스: 동글 → 폰 핫스팟 → IP → 브리지(순정 내비 logcat → 콤마 당근 UDP 7706).
# 0.3.0: 보내기를 TCP 7712(nc)에서 UDP 7706(bin/udpsend)으로. 콤마는 당근이 보내는 상태(UDP 7705)로 찾고, 받는지도 그걸로 안다.
# NEMESIS mode=restart 로 돈다. 5번 연달아 죽으면 꺼지므로 기다릴 일은 모두 안에서 sleep 으로 처리하고 끝나지 않는다.
. /data/nemesis/apps/dn8.bridge/lib/common.sh

RP=/proc/net/rtl88x2bu/wlan0
SV=$RP/survey_info
KO=$P/bin/88x2bu.ko
# 0.4.0: AP를 같이 쓰는 드라이버(일부 업데이트). 설정 driver_md5=<32자리>가 있으면 그 값으로 확인한다
# (드라이버 파일만 바꿔 끼울 때). 형식이 틀린 값은 쓰지 않고 패키지 기본값으로 확인한다.
KO_MD5=6bdd95e6fbbac2f2f9659233dd74e401
ko_md5() {   # → KM (로그가 섞이지 않게 $( )로 부르지 않는다)
  KM=$KO_MD5
  [ -z "$DRIVER_MD5" ] && return 0
  case "$DRIVER_MD5" in
    *[!0-9a-f]*) ;;
    *) [ ${#DRIVER_MD5} = 32 ] && { KM=$DRIVER_MD5; return 0; } ;;
  esac
  blog "driver: config driver_md5 is not 32 lowercase hex -> using the package md5"
}
AWK=$P/bin/bridge.awk
# 0.3.2(12-02 실차): 업데이트 뒤 새 서비스가 살아 있는 예전 파이프(예전 awk·예전 설정)를 그대로 물려받아 주행 내내 돈 일이 있었다.
# 그래서 파이프를 띄울 때 "패키지 버전 + awk·udpsend 파일 md5 + awk에 넘기는 설정"을 pipe.sig에 적고(A1),
# 지금 값과 다르면 살아 있어도 다시 띄운다. 업데이트 때는 postinstall이 옛 파이프를 먼저 끝낸다(A2). 이것은 그 뒤의 지킴이.
# 업데이트(awk가 바뀜)와 설정 바꾸기(debug, tiles, conflict 등) 모두 다음 고리(약 2초)에 반영된다.
AWK_MD5=$($BB md5sum $AWK 2>/dev/null | $BB cut -c1-32)
UDP_MD5=$($BB md5sum $P/bin/udpsend 2>/dev/null | $BB cut -c1-32)
WPC_MD5=$($BB md5sum $P/bin/wpactl 2>/dev/null | $BB cut -c1-32)   # 링크 도우미(파이프와 무관): state wpactl과 시작 로그에
PKGV=$($BB grep -s '^package-version=' $P/NEMESIS.data | $BB cut -d= -f2)

blog "start pid $$ boot $(bootid) uptime $(up)"
state_set bridge starting

# ---------- 동글 드라이버 ----------
# 연속 실패 방지: insmod 직전에 "insmod.trying <bootid>"를 쓰고, wlan0이 뜬 뒤 60초 버티면 지운다.
# 부팅했는데 다른 부팅의 trying이 남아 있으면 = 지난번 드라이버를 올리다 재부팅된 것 → 이번 부팅은 올리지 않는다(표시를 skip으로 바꿈).
# skip 표시가 남은 채 다시 부팅하면 그때는 다시 시도한다.
DRV_SKIP=0
drv_guard_check() {
  _t=$C/insmod.trying
  [ -f $_t ] || return 0
  _c=$($BB cat $_t)
  case "$_c" in
    "skip "*) [ "${_c#skip }" = "$(bootid)" ] && return 1; $BB rm -f $_t; return 0 ;;
    *) [ "$_c" = "$(bootid)" ] && return 0
       echo "skip $(bootid)" > $_t; sync
       blog "driver: previous boot rebooted while loading the driver -> not loading this boot"
       toast "동글 드라이버를 올리다 재부팅된 흔적이 있어 이번 시동에는 안 올림"
       return 1 ;;
  esac
}
usbfs_guard() {
  # 순정 USB 서비스가 새 장치에 AOA 요청을 보내면 동글 칩이 먹통이 됨 → 외부 포트 버스의 빈 번호 자리에 빈 폴더(재부팅하면 사라짐)
  _b=
  for _h in /sys/bus/usb/devices/usb[0-9]*; do
    case "$(cd -P $_h 2>/dev/null && pwd -P)" in *dwc_otg*) _b=$($BB cat $_h/busnum); break ;; esac
  done
  [ -n "$_b" ] || return 1          # 외부 포트 버스(dwc_otg)가 아직 없음: 세우지 못함
  DWC_BUS=$_b
  _bd=/dev/bus/usb/$($BB awk -v n=$_b 'BEGIN { printf "%03d", n }')
  [ -d $_bd ] || return 1             # usbfs 버스 폴더가 아직 없음
  _i=2; _g=0
  while [ $_i -le 127 ]; do
    _n=$_bd/$($BB awk -v n=$_i 'BEGIN { printf "%03d", n }')
    [ -e $_n ] || { mkdir $_n 2>/dev/null && _g=$((_g+1)); }
    _i=$((_i+1))
  done
  [ $_g -gt 0 ] && blog "usbfs guard: $_bd, $_g slots"
  return 0
}
ensure_driver() {
  loaded 88x2bu && return 0
  [ $DRV_SKIP = 1 ] && return 1
  drv_guard_check || { DRV_SKIP=1; return 1; }
  ko_md5
  [ "$($BB md5sum $KO 2>/dev/null | $BB awk '{print $1}')" = "$KM" ] || { blog "driver: md5 mismatch (want $KM$([ "$KM" != $KO_MD5 ] && echo ' from config'))"; DRV_SKIP=1; return 1; }
  usbfs_guard || { blog "driver: usbfs guard not armed yet -> not loading"; return 1; }
  # R5(11-30): 순정 USB 서비스가 동글에 AOA(액세서리 모드) 요청을 보냈는지. 개수와 첫 시각만.
  _aoa=$(logcat -d -v time 2>/dev/null | $BB grep -E 'startAccessory|locateGoogleDevice|UsbAccesory|UsbTransport : init|mUsbTransport.init\(\) ret')
  blog "aoa lines before insmod: $(echo "$_aoa" | $BB grep -c .) first=$(echo "$_aoa" | $BB head -1 | $BB cut -c1-18)"
  bootid > $C/insmod.trying; sync
  state_set insmod_uptime $(up)
  blog "driver: insmod"
  $BB rm -f $C/insmod.rc
  ( /system/bin/insmod $KO ifname=wlan0 if2name=kpp%d rtw_country_code=KR > $C/insmod.out 2>&1; echo $? > $C/insmod.rc ) &
  _w=0
  while [ $_w -lt 15 ] && [ ! -s $C/insmod.rc ]; do sleep 1; _w=$((_w+1)); done
  if loaded 88x2bu; then blog "driver: loaded (${_w}s)"; return 0; fi
  blog "driver: insmod failed rc=$($BB cat $C/insmod.rc 2>/dev/null) $($BB cat $C/insmod.out 2>/dev/null)"
  $BB rm -f $C/insmod.trying
  return 1
}
# 부팅 때부터 꽂혀 있던 동글에는 드라이버가 올라와도 붙지 않는다(11-30 차: 동글 인식 11초, 드라이버 99초, wlan0 없음,
# 손으로 다시 꽂자 바로 붙음). 꽂혀 있는데 인터페이스에 드라이버가 없으면 authorized 0→1로 소프트웨어로 뺐다 꽂는다
# (차에서 시험: 약 25초 만에 핫스팟·콤마까지 다시 붙음).
DONGLE_ID=0bda:b812
dongle_unbound() {   # 출력: 장치 경로(/sys/bus/usb/devices/1-1)
  for _d in /sys/bus/usb/devices/[0-9]*-*; do
    case "$_d" in *:*) continue ;; esac
    [ "$($BB cat $_d/idVendor 2>/dev/null):$($BB cat $_d/idProduct 2>/dev/null)" = "$DONGLE_ID" ] || continue
    [ -e "$_d/${_d##*/}:1.0/driver" ] && continue
    echo $_d; return 0
  done
  return 1
}
# R2(11-30): authorized 0→1만 쓴다. 대상은 id로 찾은 경로(허브 뒤면 1-1.x), 허브·모뎀 버스(tcc-ehci) 장치는 안 건드린다.
# 쓰기 직전에 "드라이버 없음"을 다시 확인한다(붙어 있는 장치는 절대 안 건드림). 1을 쓰기 전에 가드를 다시 세우고, 1이 됐는지 읽어 확인.
# R3: 부팅당 최대 3번(10초, 30초, 60초 뒤). 그래도 안 되면 fault=dongle-nobind, 알림 한 번, 그 뒤로는 손으로 꽂기를 기다린다.
#   뒤집는 동안 재부팅되면 다음 부팅에 표시(replug.trying)가 남는다. 두 부팅 연속 그러면 자동 뺐다 꽂기를 끈다.
dongle_replug() {
  _d=$1
  [ -e "$_d/${_d##*/}:1.0/driver" ] && { blog "replug: $_d is bound now, skipped"; return 1; }
  [ "$($BB cat $_d/busnum 2>/dev/null)" = "${DWC_BUS:-1}" ] || { blog "replug: $_d not on the external bus, skipped"; return 1; }
  if [ ${RPN:-0} = 0 ]; then
    # R5: 처음 뒤집기 전의 상태
    blog "replug evidence: authorized=$($BB cat $_d/authorized 2>/dev/null) bConfigurationValue=$($BB cat $_d/bConfigurationValue 2>/dev/null) ifdriver=$( (cd -P $_d/${_d##*/}:1.0/driver 2>/dev/null && pwd -P) | $BB sed 's#.*/##')"
  fi
  RPN=$(( ${RPN:-0} + 1 )); state_set replugs $RPN
  blog "dongle plugged but driver not bound -> software replug #$RPN ($_d)"
  bootid > $C/replug.trying; sync
  echo 0 > $_d/authorized; sleep 2
  usbfs_guard
  _k=0
  while [ $_k -lt 4 ]; do
    echo 1 > $_d/authorized 2>/dev/null
    [ "$($BB cat $_d/authorized 2>/dev/null)" = 1 ] && break
    _k=$((_k + 1)); blog "replug: authorized not 1 after write (try $_k)"; sleep 1
  done
  $BB rm -f $C/replug.trying; sync
  return 0
}
replug_guard_check() {   # 서비스 시작 때 한 번
  REPLUG_OFF=0
  if [ -f $C/replug.trying ]; then
    if [ "$($BB cat $C/replug.trying)" = "$(bootid)" ]; then $BB rm -f $C/replug.trying   # 같은 부팅에서 서비스만 다시 뜸
    else
      _n=$(( $($BB cat $C/replug.crash 2>/dev/null || echo 0) + 1 )); echo $_n > $C/replug.crash; $BB rm -f $C/replug.trying; sync
      blog "replug: previous boot ended during a replug ($_n in a row)"
    fi
  else
    # 연속이 끊기면 0으로(이미 2 이상으로 꺼진 상태는 그대로: 다시 켜려면 $C/replug.crash를 지운다)
    _n=$($BB cat $C/replug.crash 2>/dev/null || echo 0); [ "$_n" = 1 ] && echo 0 > $C/replug.crash
  fi
  [ "$($BB cat $C/replug.crash 2>/dev/null || echo 0)" -ge 2 ] && { REPLUG_OFF=1; state_set fault replug-disabled; blog "FAULT: two boots in a row ended during a replug -> automatic replug off (to re-enable: rm /data/nemesis/dn8/replug.crash)"; }
  return 0
}
# 순정 Wi-Fi가 켜졌는지: bcmdhd module은 고리마다 보고, settings는 60초에 한 번만 묻는다.
# settings는 app_process를 띄워 한 번에 CPU를 1초쯤 쓴다. 고리마다(2~5초) 물으면 core 하나의 22%였다(12-06 주행 중).
SWT=; SWV=
stock_wifi_on() {
  loaded bcmdhd && return 0
  read _sw _r < /proc/uptime; _sw=${_sw%%.*}
  if [ -z "$SWT" ] || [ $(( _sw - SWT )) -ge 60 ]; then SWV=$(settings get global wifi_on 2>/dev/null); SWT=$_sw; fi
  [ "$SWV" = 1 ]
}

# ---------- 핫스팟 접속 ----------
ifx() { $BB cat /sys/class/net/wlan0/ifindex 2>/dev/null; }
oper() { $BB cat /sys/class/net/wlan0/operstate 2>/dev/null; }
fwidle() { [ "$($BB cat $RP/fwstate 2>/dev/null | $BB tr -d ' \n')" = "fwstate=0x8" ]; }
# r8: 멈췄거나(STOP) 신호 처리가 걸린 wpa_supplicant는 TERM으로 안 죽는다. 예전엔 pid 파일만 지워서 옛 것이 ctrl 소켓을 쥔 채
# 새 것이 떠 PING이 계속 실패했다(12-02 차 SIGSTOP 시험: 옛 것이 풀릴 때까지 회복 못 함). → 3초 기다려도 남아 있으면 KILL
wpa_stop() {
  pidfile_alive $C/wpa.pid wpa_supplicant || { $BB rm -f $C/wpa.pid; return 0; }
  _wsp=$_pid; kill $_wsp 2>/dev/null; _wsi=0
  while $BB grep -q wpa_supplicant /proc/$_wsp/cmdline 2>/dev/null && [ $_wsi -lt 6 ]; do $BB usleep 500000; _wsi=$((_wsi + 1)); done
  if $BB grep -q wpa_supplicant /proc/$_wsp/cmdline 2>/dev/null; then
    kill -9 $_wsp 2>/dev/null; blog "link: wpa_supplicant $_wsp did not end on TERM in 3s -> KILL"
  fi
  $BB rm -f $C/wpa.pid
}
# 0.3.3(12-02 실차): busybox killall udhcpc는 아무것도 못 끝낸다(프로세스 이름이 busybox). 그래서 링크를 다시 시작할 때마다
# 옛 udhcpc가 쌓였고(3개 확인), 핫스팟이 다시 켜져도 bound 상태의 옛 것이 T1(30분)까지 DHCP를 안 보내 "붙었는데 IP 없음"이 됐다.
# 이제 명령줄로 우리 것(udhcpc -i wlan0 ... 우리 dhcp.sh)만 골라 끝낸다. DHK = 끝낸 개수.
dh_kill() {
  DHK=0
  for _p in $($BB grep -s -l "[u]dhcpc" /proc/[0-9]*/cmdline 2>/dev/null | $BB cut -d/ -f3); do
    _c=$($BB tr '\0' ' ' < /proc/$_p/cmdline 2>/dev/null)
    case "$_c" in *udhcpc*"-i wlan0"*"$W/dhcp.sh"*) kill $_p 2>/dev/null && DHK=$((DHK + 1)) ;; esac
  done
}
dh_stop() { dh_kill; $BB rm -f $C/udhcpc.pid $W/lease; }
write_wpa_conf() {
  # wpa_supplicant은 wifi(1010) 사용자로 돈다 → system:wifi 660, ctrl 폴더는 wifi 소유
  mkdir -p $W/ctrl
  $BB chown 0:1010 $W 2>/dev/null; chmod 750 $W
  $BB chown 1010:1010 $W/ctrl 2>/dev/null; chmod 770 $W/ctrl
  umask 027
  $BB printf 'ctrl_interface=%s\nap_scan=1\ncountry=KR\np2p_disabled=1\nupdate_config=0\n' $W/ctrl > $W/wpa.conf
  $BB awk '{ sub(/\r$/, "") } /^[ \t]*#/ { next }
    index($0, "ssid=") == 1 && s == "" { s = substr($0, 6) }
    index($0, "psk=") == 1 && p == "" { p = substr($0, 5) }
    END {
      if (s == "" || p == "" || length(p) < 8 || length(p) > 63 || index(s, "\"") || index(p, "\"")) exit 1
      printf "network={\n\tssid=\"%s\"\n\tpsk=\"%s\"\n\tkey_mgmt=WPA-PSK\n\tproto=RSN\n\tieee80211w=1\n\tscan_ssid=1\n}\n", s, p
    }' $W/wifi.conf >> $W/wpa.conf
  _rc=$?
  umask 022
  $BB chown 1000:1010 $W/wpa.conf 2>/dev/null; chmod 660 $W/wpa.conf
  chcon u:object_r:wifi_data_file:s0 $W $W/ctrl $W/wpa.conf 2>/dev/null
  return $_rc
}
write_dhcp_sh() {
  # busybox 1.8.1 udhcpc는 스크립트에 자기 변수만 넘긴다 → 고정 경로에 쓴다
  cat > $W/dhcp.sh <<'EOS'
#!/system/bin/sh
BB=/system/bin/busybox
case "$1" in
  bound|renew)
    if [ "$1" = bound ] && $BB ifconfig | $BB awk '/^[^ \t]/ { dev = $1 } dev != "wlan0" && /inet addr:/' | $BB grep -q "addr:${ip%.*}\."; then
      echo "$1 ip=$ip REFUSED: subnet already used by another interface" >> /data/nemesis/wifi/dhcp-events.txt; exit 1
    fi
    $BB ifconfig $interface $ip netmask ${subnet:-255.255.255.0}
    echo "$1 ip=$ip router=$router lease=$lease" >> /data/nemesis/wifi/dhcp-events.txt
    echo "$ip $router" > /data/nemesis/wifi/lease ;;
  deconfig) $BB ifconfig $interface 0.0.0.0; rm -f /data/nemesis/wifi/lease; echo deconfig >> /data/nemesis/wifi/dhcp-events.txt ;;
  *) echo "$1" >> /data/nemesis/wifi/dhcp-events.txt ;;
esac
EOS
  chmod 755 $W/dhcp.sh
}
dh_events() {   # dhcp.sh가 쓴 일을 로그로(내용은 IP뿐)
  [ -f $W/dhcp-events.txt ] || return 0
  while read _l; do blog "dhcp: $_l"; done < $W/dhcp-events.txt
  $BB rm -f $W/dhcp-events.txt
}
# 0.4.0: AP(kpp0)가 떠 있으면 wlan0 down/up은 같은 칩의 AP까지 흔들 수 있어 HUP만 쓴다
ap_on() { [ -s /dev/.dn8-ap ]; }
kick() {   # $1 = hup | updown
  if [ "$1" = hup ] || ap_on; then pidfile_alive $C/wpa.pid wpa_supplicant && kill -HUP ${_pid}; blog "link: SIGHUP"
  else $BB ifconfig wlan0 down 2>/dev/null; sleep 2; $BB ifconfig wlan0 up 2>/dev/null; blog "link: wlan0 down/up"; fi
}
v6off() {
  echo 0 > /proc/sys/net/ipv6/conf/wlan0/accept_ra 2>/dev/null
  echo 1 > /proc/sys/net/ipv6/conf/wlan0/disable_ipv6 2>/dev/null
}
# 동글이 꽂혀 있는 동안 한 번: ifconfig up, wpa_supplicant, 검색 시작
link_start() {
  IFX=$(ifx); IP=; R=
  wpa_stop; dh_stop
  $BB ifconfig wlan0 up 2>/dev/null; sleep 2
  if [ ! -s $W/wifi.conf ] || ! write_wpa_conf; then
    blog "link: no valid wifi.conf (ssid=, psk=) -> waiting"
    toast_once nowifi "핫스팟 정보(wifi.conf)가 없거나 형식이 틀림 — SSD로 넣어 주세요"
    return 1
  fi
  write_dhcp_sh
  SLOW=; SW=
  /system/bin/wpa_supplicant -D nl80211 -i wlan0 -c $W/wpa.conf > /dev/null 2>&1 &
  echo "$! $(bootid)" > $C/wpa.pid
  sleep 3
  # 안드로이드용 wpa_supplicant는 시작할 때 스스로 검색하지 않는다 → SIGHUP, 15초 뒤에도 대기면 down/up
  kick hup; sleep 15
  fwidle && [ "$(oper)" != up ] && kick updown
  LK=$(up)
  # PING은 띄운 지 약 18초 뒤(위 3+15초). 그래도 제어 소켓이 늦게 생길 수 있어 1초 간격 3번까지 해 보고 fail로 적는다(r2 검토 1)
  WCLI_OK=; _w=fail; _i=0
  while [ -x $WPACLI ] && [ $_i -lt 3 ]; do
    [ "$(wcli PING)" = PONG ] && { WCLI_OK=1; _w=ok; break; }
    _i=$((_i + 1)); [ $_i -lt 3 ] && sleep 1
  done
  state_set wpactl "$_w $WPC_MD5"; blog "link: wpactl PING $_w"
  return 0
}
# 0.4.0 찾기 규칙(12-02): AP가 떠 있고 핫스팟이 없으면, 동글이 잡힌 뒤 3분은 지금처럼 찾고 그 뒤로는 1분에 한 번만 찾는다
# (찾는 동안 같은 칩의 AP가 0.1~0.6초씩 밀림, 12-02 실측). 빨리 붙이려면 허브에서 동글을 다시 꽂으면 된다(3분이 다시 시작).
# 방법: DISCONNECT로 스스로 찾기를 멈추고, 1분마다 RECONNECT(찾고 붙기), 15초 안에 못 붙으면 다시 DISCONNECT.
# 유닛에는 wpa_cli가 없다(11-28 수집에서 이미 확인: wpa_cli·iw·iwlist 없음) → bin/wpactl(우리 도우미)이 제어 소켓에 직접 보낸다.
#   보내는 명령은 PING·DISCONNECT·RECONNECT뿐, 명령마다 2초 제한, 답 내용은 찍지 않는다(PONG/OK/FAIL 한 단어).
#   실패하면(답 없음·다른 답) wpa_supplicant가 DISCONNECT로 멈춘 채 남았을 수 있다(SIGHUP이 그 상태를 푸는지는 모름).
#   그래서 wpa_supplicant를 끝내고 다음 고리에서 새로 띄운다(link_start: 새 프로세스는 스스로 찾음, PING도 다시 해서 도우미를 다시 쓸지 정함).
#   느린 찾기 중 AP가 꺼질 때도 RECONNECT가 안 되면 같은 길(12-02 조건 2: 도우미가 고리를 붙잡지 않고 지금 길로).
WPACLI=$P/bin/wpactl
wcli() { $WPACLI $W/ctrl wlan0 "$1" 2>/dev/null; }
wpa_restart() {   # $1 = 이유
  SLOW=; SW=; WCLI_OK=; state_set wpactl "fail $WPC_MD5"
  blog "scan: $1 -> restarting wpa_supplicant (normal search)"; wpa_stop
}
slow_off() {   # $1 = 이유. 느린 찾기를 끝내고 스스로 찾기를 되살린다
  [ -n "$SLOW" ] || return 0
  [ "$(wcli RECONNECT)" = OK ] || { wpa_restart "$1, RECONNECT failed"; return 0; }
  SLOW=; SW=; blog "scan: $1 -> normal search again"
}
wsend() {   # $1 = DISCONNECT|RECONNECT
  [ "$(wcli $1)" = OK ] && return 0
  wpa_restart "wpactl $1 failed"; return 1
}
scan_slow() {
  if [ -z "$SLOW" ]; then
    SLOW=1; SW=; LK=$(up)
    wsend DISCONNECT || return 0
    blog "scan: no hotspot ${SLOWAFTER}s after the dongle came up and the AP is on -> one search per minute (replug the dongle to search fast)"
    return 0
  fi
  if [ -n "$SW" ]; then
    [ $(( $(up) - SW )) -ge 15 ] && { SW=; wsend DISCONNECT; }
  elif [ $(( $(up) - LK )) -ge 60 ]; then
    LK=$(up); SW=$(up); wsend RECONNECT
  fi
}
SLOWAFTER=180

# ---------- 콤마 ----------
# UDP라 연결이 없다 → 당근이 죽은 옛 연결을 붙들고 새 연결을 안 읽는 일(TCP 7712, 11-30 차에서 두 번)이 없다.
# 콤마를 미리 찾지 않는다. udpsend가 7705에서 당근의 상태 메시지("Carrot2"가 든 데이터그램)를 듣고
#   - 그 출발지를 콤마로 삼는다(auto). 처음엔 지난번 주소(comma.ip)로 바로 보낸다(auto:<주소>).
#   - 받는 개수로 당근이 우리 것을 받는지 안다: 받는 동안 당근은 0.2초마다 우리에게 직접(유니캐스트), 아니면 1초마다 방송.
# udpsend 상태 파일(5초마다, /dev = 메모리라 플래시에 안 씀):
#   "sent N errors N toolong N partial N last_errno N up S peer <ip|none> dest <ip|none> rx N rx5 N rx_age S other N nodest N"
# 판정: rx5 >= 15 → taking(받는 중), 1..14 → seen(보이나 우리 것은 안 받음), 15초 넘게 0 → silent(fault=comma-silent).
#   한 번도 못 봤으면 udpsend 시작 뒤 60초까지는 silent로 치지 않는다(시동 직후 콤마가 늦게 켜짐). taking·seen이 되면 그 fault를 지운다.
#   알림은 taking으로 바뀔 때만, 5분에 한 번까지(E3). silent는 알림 없이 상태와 로그만.
#   silent여도 파이프는 다시 띄우지 않는다(UDP는 다시 붙을 것이 없음): 계속 보내며 상태만 알린다.
# 알려진 한계(받아들임): 같은 핫스팟의 다른 기기가 7705로 "Carrot2"를 보내면, 진짜 콤마가 3초 넘게 조용할 때 그쪽으로 바뀔 수 있다.
#   핫스팟은 사용자 것이고 보내는 내용에 위치는 없다.
US=/dev/.dn8-udp.state
CSTATE=
comma_watch() {
  [ -s $US ] || return 0
  set -- $($BB cat $US 2>/dev/null)
  [ "${13}" = peer ] && [ "${19}" = rx5 ] && [ "${21}" = rx_age ] || return 0
  _peer=${14}; _rx5=${20}; _age=${22}; _up=${12}
  if [ "$_peer" != none ] && [ "$_peer" != "$CM" ]; then
    CM=$_peer; state_set comma $CM; blog "comma $CM (from its status on 7705)"
    [ "$COMMA_IP" = auto ] && [ "$($BB cat $C/comma.ip 2>/dev/null)" != "$CM" ] && echo $CM > $C/comma.ip
  fi
  if [ "$_rx5" -ge 15 ]; then _cs=taking
  elif [ "$_rx5" -ge 1 ]; then _cs=seen
  elif [ "$_age" -ge 15 ] || { [ "$_age" = -1 ] && [ "$_up" -ge 60 ]; }; then _cs=silent
  else _cs=$CSTATE; fi
  [ "$_cs" = "$CSTATE" ] && return 0
  CSTATE=$_cs; state_set comma_state $_cs
  case $_cs in
    taking) blog "comma $CM is taking our data (status $_rx5 per 5 s)"
            $BB grep -q '^fault=comma-silent$' $C/state && state_set fault ""
            toast_once running "브리지 전송 중 → 콤마 $CM" ;;
    seen)   blog "comma ${CM:-?} seen but not taking our data (status $_rx5 per 5 s)"
            $BB grep -q '^fault=comma-silent$' $C/state && state_set fault "" ;;
    silent) if [ "$_age" = -1 ]; then blog "comma silent (no status yet, ${_up}s after start); still sending"
            else blog "comma silent (no status for ${_age}s); still sending"; fi
            state_set fault comma-silent ;;
  esac
}

# ---------- 브리지 파이프 ----------
pipe_stop() {
  pidfile_kill $C/bl.pid logcat
  sleep 1
  pidfile_kill $C/pipe.pid udpsend
}
pipe_sig() { echo "$(bootid) $PKGV $AWK_MD5 $UDP_MD5 $SCHOOL_CAP $UNKNOWN_LIMIT $FILL $FILL_MAX $TILES $CONFLICT $DEBUG $COMMA_IP"; }
pipe_start() {
  MK=dn8mark-$$-$(up); /system/bin/log -t dn8bridge $MK
  _dbg=; [ "$DEBUG" = 1 ] && _dbg="-v DEBUG=1 -v DBGFILE=$C/bridge_dbg.txt"
  # 공공데이터 채움(v0.6.1부터 브리지 awk 안에서 조회): fill=0이면 조회 안 함, fill_max=0이면 상한 없음(110까지), tiles=칸 폴더
  _fm=$FILL_MAX; [ "$_fm" = 0 ] && _fm=110
  # 지난 실행의 조회 통계를 기록에 덧붙인다(실행마다 날짜를 붙여)
  [ -s $C/limit_stat ] && { echo "$($BB date '+%m-%d %H:%M') $($BB cat $C/limit_stat)" >> $C/limit_stat.log; rm -f $C/limit_stat; }
  # 받는 곳: 설정에 콤마 주소가 있으면 그 주소, 아니면 auto(지난번 주소가 있으면 auto:<주소>로 바로 보내기 시작)
  if [ "$COMMA_IP" != auto ]; then UDEST=$COMMA_IP
  else _s=$($BB cat $C/comma.ip 2>/dev/null); if [ -n "$_s" ]; then UDEST=auto:$_s; else UDEST=auto; fi; fi
  # 보낸 줄은 저장하지 않는다. 개수는 udpsend 상태 파일(sent)에. WRAP=0 = UDP 7706용(껍데기 {"rgdata":...} 없이 한 줄 = 한 데이터그램)
  $BB rm -f $US
  ( logcat -v threadtime -s ExSL ClusterService SystemService CoNA dn8bridge 2>/dev/null & echo "$! $(bootid)" > $C/bl.pid; wait ) \
    | { $BB awk -v MARK=$MK -v WRAP=0 -v SCHOOL_CAP=$SCHOOL_CAP -v UNKNOWN_LIMIT=$UNKNOWN_LIMIT -v FILL=$FILL -v FILL_MAX=$_fm -v TILES=$TILES -v CONFLICT=$CONFLICT -v STATFILE=$C/limit_stat $_dbg -f $AWK; echo "$? $(up)" > $C/bridge_awk.rc; } \
    | $P/bin/udpsend $UDEST 7706 $US 7705 > /dev/null 2>&1 &
  echo "$! $(bootid)" > $C/pipe.pid
  pipe_sig > $C/pipe.sig
  CSTATE=
  PSTART=$(up)
}
# 살아 있음 = udpsend(파이프 끝)·logcat·브리지 awk가 모두 있음. awk는 명령줄의 MARK로 찾는다
# ([d]로 써서 찾는 grep 자신은 안 걸리게, -s 필수: 훑는 사이 사라진 프로세스가 있으면 rc=2). 콤마가 조용한 것(silent)은 다시 띄울 이유가 아니다.
pipe_alive() {
  PWHY=
  pidfile_alive $C/pipe.pid udpsend && pidfile_alive $C/bl.pid logcat || return 1
  _os=$($BB cat $C/pipe.sig 2>/dev/null)
  [ "$_os" = "$(pipe_sig)" ] || { PWHY=changed; POLD=${_os:-none}; return 1; }
  [ -z "$MK" ] && return 0
  [ -n "$($BB grep -s -l "MARK=[d]${MK#d}" /proc/[0-9]*/cmdline 2>/dev/null)" ]
}

# ---------- 허브 허용 (11-30 결정) ----------
# 순정 커널은 바깥 허브를 모두 거부한다(hub_probe: hdev->level == 1이면 "hub nested too deep", -E2BIG).
# bin/hubunlock.ko가 그 비교 하나(hub_probe+0x4c, cmp r3,#1)를 메모리에서 #6(일반 리눅스 값)으로 바꾼다.
# - 모듈은 hub_probe 주소 끝자리와 그 자리의 명령어가 정확히 맞을 때만 쓰고(아니면 아무것도 안 쓰고 거부), 읽어 확인한다.
# - 모듈은 일부러 오류로 끝나 커널에 남지 않는다: insmod "Try again" = 방금 바꿈, "File exists" = 이번 부팅에 이미 바뀜.
# - 바꾼 것은 메모리에만 있어 재부팅하면 순정으로 돌아간다 → 부팅마다 한 번.
# 연속 실패 방지: insmod 직전에 hub.trying(bootid)을 쓰고 끝나면 지운다. 다음 부팅에 남아 있으면 = 바꾸는 중에 부팅이 끝남.
# 두 부팅 연속이면 허브 허용을 끈다(fault=hub-patch-disabled, 다시 켜려면 rm /data/nemesis/dn8/hub.crash).
# 끄기: 설정 hub=0. 꺼지거나 거부되면 허브 뒤의 동글은 안 붙으므로 알림으로 "동글을 헤드유닛에 바로" 안내.
HUB_KO=$P/bin/hubunlock.ko
HUB_KO_MD5=2513985ca42ee60018c95a744d3f26e1
hub_patch() {
  [ "$HUB" = 1 ] || { blog "hub: off in config"; state_set hub off; return 0; }
  if [ -f $C/hub.trying ]; then
    if [ "$($BB cat $C/hub.trying)" != "$(bootid)" ]; then
      _n=$(( $($BB cat $C/hub.crash 2>/dev/null || echo 0) + 1 )); echo $_n > $C/hub.crash
      blog "hub: previous boot ended while patching ($_n in a row)"
    fi
    $BB rm -f $C/hub.trying; sync
  else
    _n=$($BB cat $C/hub.crash 2>/dev/null || echo 0); [ "$_n" = 1 ] && echo 0 > $C/hub.crash
  fi
  if [ "$($BB cat $C/hub.crash 2>/dev/null || echo 0)" -ge 2 ]; then
    state_set hub disabled; state_set fault hub-patch-disabled
    blog "FAULT: two boots in a row ended while patching -> hub support off (to re-enable: rm /data/nemesis/dn8/hub.crash)"
    toast "허브 기능을 껐습니다(패치 중 재부팅 2번). 동글을 헤드유닛에 바로 꽂아 주세요"
    return 1
  fi
  [ "$($BB md5sum $HUB_KO 2>/dev/null | $BB awk '{print $1}')" = "$HUB_KO_MD5" ] || { blog "hub: module md5 mismatch -> not patching"; state_set hub bad-module; return 1; }
  bootid > $C/hub.trying; sync
  _o=$(/system/bin/insmod $HUB_KO 2>&1)
  $BB rm -f $C/hub.trying; sync
  _m=$(dmesg 2>/dev/null | $BB grep 'hubunlock' | $BB tail -1 | $BB sed 's/^[^]]*\] //')
  case "$_o" in
    *"Try again"*) state_set hub patched; blog "hub: patched at uptime $(up): $_m" ;;
    *"File exists"*) state_set hub patched; blog "hub: already patched this boot" ;;
    *) state_set hub refused; state_set fault hub-patch-refused
       blog "FAULT: hub patch refused, nothing written: $_o / $_m"
       toast "허브 기능을 쓸 수 없습니다(커널이 다름). 동글을 헤드유닛에 바로 꽂아 주세요"
       return 1 ;;
  esac
  hub_bind
  return 0
}
# 패치 전에 잡혀 거부된 허브(드라이버 없는 허브 인터페이스, 외부 포트 버스만)를 다시 붙인다.
# 먼저 hub 드라이버에 bind, 안 되면 그 허브 장치를 authorized 0→1(동글 뺐다 꽂기와 같은 방식).
hub_bind() {
  for _i in /sys/bus/usb/devices/${DWC_BUS:-1}-*:*; do
    [ -d "$_i" ] || continue
    [ "$($BB cat $_i/bInterfaceClass 2>/dev/null)" = 09 ] || continue
    [ -e $_i/driver ] && continue
    echo ${_i##*/} > /sys/bus/usb/drivers/hub/bind 2>/dev/null; sleep 1
    if [ -e $_i/driver ]; then blog "hub: bound ${_i##*/}"; continue; fi
    _hd=${_i%:*}
    blog "hub: bind ${_i##*/} failed -> authorized 0/1 on ${_hd##*/}"
    echo 0 > $_hd/authorized; sleep 2; usbfs_guard; echo 1 > $_hd/authorized; sleep 2
    if [ -e $_i/driver ]; then blog "hub: bound ${_i##*/} after authorized 0/1"; else blog "hub: ${_i##*/} still not bound"; state_set fault hub-not-bound; fi
  done
}

# ---------- 본 순서 ----------
# R1(11-30): 맨 먼저 usbfs 가드. 부팅 때 꽂혀 있던 동글에 순정 USB 서비스가 AOA를 보내기 전에 막는다(부팅 완료를 기다리기 전).
# 버스가 아직 없으면 세워질 때까지 1초마다 다시(C1). 드라이버는 가드가 선 뒤에만 올린다(ensure_driver도 확인).
_g0=$(up); _gf=0
until usbfs_guard; do
  sleep 1
  [ $_gf = 0 ] && [ $(( $(up) - _g0 )) -ge 60 ] && { _gf=1; state_set fault guard-not-armed; blog "FAULT: usbfs guard not armed after 60 s (external bus not found), still trying; no driver until it is"; }
done
[ $_gf = 1 ] && $BB grep -q '^fault=guard-not-armed$' $C/state && state_set fault ""
state_set guard_armed_uptime $(up); blog "usbfs guard armed at uptime $(up)"
state_set replugs 0; state_set bound_uptime ""; RPN=0; BOUND=
replug_guard_check
# 0.2.x의 따로 돌던 조회(limit 서비스)가 남아 있으면 끈다(0.3.0부터 브리지 awk 안에서 조회).
# 매니페스트에서 빠진 서비스를 NEMESIS가 안 끄면 limit.sh 고리가 조회를 다시 띄우므로 고리부터 끈다(명령줄로 찾음).
for _p in $($BB grep -s -l "dn8.bridge/svc/[l]imit.sh" /proc/[0-9]*/cmdline 2>/dev/null | $BB cut -d/ -f3); do
  [ "$_p" != $$ ] && kill $_p 2>/dev/null && blog "killed leftover limit service pid $_p"
done
pidfile_kill $C/lk.pid logcat
# 허브 허용은 가드가 선 뒤, 부팅 완료를 기다리기 전(허브 뒤 동글이 일찍 잡히게). 동글 드라이버(insmod)는 그 뒤 원래대로.
cfg_load; hub_patch
boot_wait
# R4: 동글이 커널에 처음 보인 시각(부팅 후 초). 시작 때 없으면(허브 뒤라 늦게 잡힘) 동글이 처음 보일 때 다시 읽는다(C3).
enum_note() {
  [ -n "$ENUMT" ] && return 0
  ENUMT=$(dmesg 2>/dev/null | $BB grep "idVendor=${DONGLE_ID%:*}, idProduct=${DONGLE_ID#*:}" | $BB head -1 | $BB sed 's/^[^[]*\[ *//; s/\].*//')
  state_set dongle_enum_uptime "$ENUMT"
}
ENUMT=; enum_note
# 업데이트 표시가 남아 있으면(업데이트가 중간에 죽음) 고장으로 남기고 지운다. 남아 있으면 진짜 삭제 때 정리를 건너뛴다.
for _f in /data/nemesis/dn8.updating /dev/.dn8-updating; do
  [ -f $_f ] || continue
  [ $_f = /dev/.dn8-updating ] && [ $(( $(up) - $($BB cat $_f 2>/dev/null || echo 0) )) -lt 600 ] && continue
  blog "FAULT: stale update flag $_f removed"; state_set fault stale-update-flag; rm -f $_f
done
STATE=; BACKOFF=5; LASTLOG=
# 0.4.0: 셋째 인자 = 상태 키(기본 bridge). 핫스팟 쪽은 link(파이프가 AP로 도는 동안 bridge=를 덮지 않게)
say() { [ "$1" != "$LASTLOG" ] && { blog "$1"; LASTLOG=$1; }; state_set ${3:-bridge} "$2"; }

# 0.4.0: 핫스팟(wlan0) 일과 브리지 파이프를 나눴다. 당근이 동글 AP(kpp0)에 붙어 있으면 핫스팟이 없어도 파이프가 돈다.
# link_step = 핫스팟 접속 한 번 보기(예전 고리의 continue는 return, 다음 고리까지 쉴 초는 LSLEEP).
link_step() {
  LSLEEP=2
  # wifi.conf가 없거나 틀리면 60초 뒤 다시(그동안 AP 쪽 파이프는 계속)
  [ -n "$LRETRY" ] && [ $(up) -lt $LRETRY ] && return 0
  LRETRY=
  if [ "$(ifx)" != "$IFX" ] || ! pidfile_alive $C/wpa.pid wpa_supplicant; then
    say "dongle present (ifindex $(ifx)) -> joining hotspot" joining link
    link_start || { LRETRY=$(( $(up) + 60 )); IFX=; return 0; }
  fi
  # wlan0이 뜬 뒤 60초 버티면 연속 실패 표시를 지운다
  [ -f $C/insmod.trying ] && [ $(( $(up) - ${LK:-0} )) -ge 60 ] && $BB grep -qv '^skip' $C/insmod.trying && $BB rm -f $C/insmod.trying
  if [ "$(oper)" != up ]; then
    say "hotspot not joined" not-joined link; state_set ip ""; [ -n "$IP" ] && WDOWN=1   # 붙어서 IP가 있던 링크가 끊김
    # 느린 찾기 중에 AP가 꺼지면(ap=0으로 바꿈, AP 실패) DISCONNECT로 멈춰 둔 찾기를 RECONNECT로 되살린다
    [ -n "$SLOW" ] && ! ap_on && slow_off "AP is off"
    if ap_on && [ -n "$WCLI_OK" ] && [ $(( $(up) - BOUND )) -ge $SLOWAFTER ]; then
      scan_slow
    # 연결 중이 아닐 때만 다시 검색을 건다(60초 간격, HUP과 down/up 번갈아; AP가 떠 있으면 HUP만)
    elif [ $(( $(up) - ${LK:-0} )) -ge 60 ]; then LK=$(up); KN=$(( ${KN:-0} + 1 )); [ $((KN % 2)) = 1 ] && kick hup || kick updown; fi
    LSLEEP=3; return 0
  fi
  [ -n "$SLOW" ] && { SLOW=; SW=; blog "scan: hotspot found -> normal search again"; }
  # 짧게 끊겼다 붙어 위의 "안 붙음"을 못 본 경우: 커널의 carrier_changes 수가 바뀌었으면 다시 붙은 것으로 본다(없는 커널이면 건너뜀)
  _cc=$($BB cat /sys/class/net/wlan0/carrier_changes 2>/dev/null)
  [ -n "$_cc" ] && [ -n "$LCC" ] && [ "$_cc" != "$LCC" ] && [ -n "$IP" ] && WDOWN=1
  LCC=$_cc
  # 0.3.3: 핫스팟에 다시 붙었으면(끊김 → 붙음) 옛 udhcpc를 끝내고 옛 주소를 지운 뒤 새로 받는다(대역이 바뀐 재시작도 같은 길)
  if [ -n "$WDOWN" ]; then
    WDOWN=; dh_stop; $BB ifconfig wlan0 0.0.0.0 2>/dev/null; IP=
    blog "link: hotspot rejoined -> fresh DHCP (stopped $DHK old udhcpc)"; LASTLOG=
  fi
  # IP: udhcpc를 계속 띄워 두면 표준대로 스스로 연장한다
  if ! pidfile_alive $C/udhcpc.pid udhcpc; then
    dh_kill; [ $DHK -gt 0 ] && blog "udhcpc: stopped $DHK leftover before starting"
    $BB rm -f $W/lease
    $BB udhcpc -f -i wlan0 -H SonataIptime -s $W/dhcp.sh > /dev/null 2>&1 &
    echo "$! $(bootid)" > $C/udhcpc.pid
    _t=0; while [ $_t -lt 20 ] && [ ! -s $W/lease ]; do sleep 1; _t=$((_t+1)); done
  fi
  dh_events
  if [ ! -s $W/lease ]; then IP=; say "joined, waiting for IP" no-ip link; state_set ip ""; LSLEEP=5; return 0; fi
  set -- $($BB cat $W/lease)
  if [ "$1" != "$IP" ]; then
    IP=$1; R=$2; LASTLOG=
    blog "ip $IP (router $R)"; state_set ip $IP; state_set link joined
    sleep 10; v6off
  fi
  return 0
}

while :; do
  cfg_load
  if [ "$ENABLED" != 1 ]; then say "disabled in config" disabled; pipe_stop; wpa_stop; dh_stop; sleep 60; continue; fi
  if stock_wifi_on; then say "stock wifi is on -> waiting" stock-wifi; sleep 60; continue; fi
  if ! ensure_driver; then say "driver not loaded -> waiting" no-driver; sleep 60; continue; fi
  if [ ! -e /sys/class/net/wlan0 ]; then
    # 동글이 빠짐: 우리 프로세스 정리(가드·드라이버는 그대로), 다시 꽂히면 처음부터 접속
    # UDP 파이프는 그대로 둔다(F1): 0.0.0.0에 묶인 소켓이라 다시 만들 것이 없고, 링크가 없는 동안은 보내기 오류로 세기만 한다
    # 0.4.0: BOUND도 비운다 → 다시 꽂으면 "3분은 지금처럼 찾기"가 다시 시작
    [ -n "$IFX" ] && { wpa_stop; dh_stop; IFX=; IP=; BOUND=; SLOW=; SW=; blog "dongle gone (bridge pipe keeps running)"; }
    say "waiting for the dongle" no-dongle; state_set ip ""
    # 꽂혀 있는데 안 붙었으면: 10초, 30초, 60초 기다려 보고 소프트웨어로 뺐다 꽂기(R3, 부팅당 3번)
    if _ud=$(dongle_unbound); then
      [ -z "$NB" ] && { NB=$(up); enum_note; }
      case ${RPN:-0} in 0) _wt=10 ;; 1) _wt=30 ;; *) _wt=60 ;; esac
      if [ $REPLUG_OFF = 1 ]; then
        [ -z "$NOBIND" ] && [ $(( $(up) - NB )) -ge 10 ] && { NOBIND=1; blog "dongle plugged but not bound, automatic replug is off -> waiting for a hand replug"; toast "동글이 꽂혀 있는데 인식이 안 됩니다. 손으로 한 번 뺐다 꽂아 주세요"; }
        sleep 5
      elif [ ${RPN:-0} -ge 3 ]; then
        state_set fault dongle-nobind
        [ -z "$NOBIND" ] && { NOBIND=1; blog "FAULT: dongle still not bound after 3 software replugs -> waiting for a hand replug"; toast "동글이 꽂혀 있는데 인식이 안 됩니다. 손으로 한 번 뺐다 꽂아 주세요"; }
        sleep 5
      elif [ $(( $(up) - NB )) -ge $_wt ]; then
        dongle_replug $_ud; NB=$(up)
      fi
    else NB=; fi
    sleep 2; continue
  fi
  # 동글이 있음: 처음이거나 다시 꽂혔으면 접속부터
  [ -z "$BOUND" ] && { BOUND=$(up); enum_note; state_set bound_uptime $BOUND; blog "wlan0 up at uptime $BOUND (replugs $RPN)"; }
  link_step
  # 브리지(UDP 7706): 핫스팟 IP가 있거나 AP가 떠 있으면 돈다. 콤마를 먼저 찾지 않는다(udpsend가 7705에서 찾는다)
  if [ -n "$IP" ] || ap_on; then
    if ! pipe_alive; then
      pipe_stop
      if [ "$PWHY" = changed ]; then
        # 프로그램이나 설정이 바뀜: 죽은 게 아니니 기다리지 않는다. 남은 awk가 끝나도록(logcat이 닫히면 끝남) 1초만.
        blog "bridge program or settings changed -> restarting the bridge (was: ${POLD#* }, now: $(pipe_sig | $BB cut -d' ' -f2-))"
        PSTART=; sleep 1
      elif [ -n "$PSTART" ]; then
        _ran=$(( $(up) - PSTART )); PSTART=
        blog "bridge ended after ${_ran}s, awk rc $($BB cat $C/bridge_awk.rc 2>/dev/null || echo running), udp: $($BB cat $US 2>/dev/null)"
        [ $_ran -ge 30 ] && BACKOFF=5
        sleep $BACKOFF; [ $BACKOFF -lt 10 ] && BACKOFF=10
      fi
      $BB rm -f $C/bridge_awk.rc
      pipe_start
      say "bridge running -> udp $UDEST:7706 ($([ -n "$IP" ] && echo "hotspot $IP")$([ -n "$IP" ] && ap_on && echo ', ')$(ap_on && echo "AP $($BB cat /dev/.dn8-ap)"))" running
    fi
    # 0.4.0: 파이프가 그대로 살아 있으면 위의 say가 안 불려 상태가 not-joined 등으로 남던 것(0.3.3 주행에서 봄) → 돌고 있음으로 고친다
    [ "$(state_get bridge)" != running ] && state_set bridge running
    comma_watch
  fi
  # 디버그 파일 상한: 2MB 넘으면 bridge_dbg.old로 옮김(하나만 남김). 약 1분마다 본다.
  DBC=$(( ${DBC:-0} + 1 ))
  if [ $((DBC % 30)) = 0 ] && [ -f $C/bridge_dbg.txt ] && { csize $C/bridge_dbg.txt; [ "${_Z:-0}" -gt 2000000 ]; }; then
    $BB mv -f $C/bridge_dbg.txt $C/bridge_dbg.old; blog "debug file over 2 MB -> rotated to bridge_dbg.old"
  fi
  sleep $LSLEEP
done
