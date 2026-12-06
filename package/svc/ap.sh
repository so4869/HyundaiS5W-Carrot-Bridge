#!/system/bin/sh
# dn8.bridge / ap 서비스 (0.4.0): 동글에 AP(kpp0)를 띄워 당근이 핫스팟 없이도 붙게 한다.
# 핫스팟(wlan0)이 켜져 있으면 AP 대역(192.168.77.0/24)과 핫스팟 대역이 늘 통하고(12-02: 휴대폰에서 당근에 붙기),
# 당근의 인터넷(업데이트)은 핫스팟으로 내보낸다(NAT). 휴대폰·PC는 헤드유닛의 핫스팟 주소로 당근에 붙는다(포트 넘기기, 설정 ap_fwd).
# 12-02 차에서 손으로 해 본 것(service/ap_test)을 서비스로 옮긴 것. 칩이 하나라 AP는 핫스팟과 같은 채널이어야 한다:
#   AP를 띄울 때 핫스팟에 붙어 있으면 그 채널, 아니면 마지막으로 붙었던 핫스팟 채널($C/ap.ch), 그것도 없으면 설정 ap_channel(기본 149).
#   핫스팟이 다른 채널로 붙으면 드라이버가 AP를 끌고 간다(12-02 확인) → 새 채널을 적어 둔다.
# 지키는 것(12-02 N1~N13):
#   N1 AP에서 들어와 wlan0이 아닌 곳(차 모뎀 rmnet 등)으로 나가는 중계는 버린다. 이 규칙이 ip_forward=1과 hostapd보다 먼저 들어간다.
#   N2 main 표와 순정 체인은 안 건드린다. 우리 규칙은 우리 체인(dn8_fwd, dn8_in, nat dn8_post, nat dn8_pre)에만, 순정 체인 맨 앞에 점프 하나.
#      기본 경로는 표 177에만, AP 대역에서 나온 것만 표 177을 본다(ip rule pref 98). 다시 넣을 때는 비우고 채우므로 겹쳐 쌓이지 않는다.
#   N3 끄기·서비스 정지·제거·업데이트 때 원상 복구(ap_stop): 체인 비우고 지움, 점프·ip rule·표 177 지움, ip_forward는 처음 값으로,
#      hostapd·dnsmasq는 pid 파일과 명령줄로 골라 끝냄.
#   N4 AP를 띄우다 부팅이 끝나는 일이 두 부팅 이어지면 AP 자동 시작을 끈다(ap.trying/ap.crash, 다시 켜기: rm /data/nemesis/dn8/ap.crash).
#   N5 AP 이름·비밀번호는 /data/nemesis/wifi/ap.conf(600)에만. 로그·state·설정(→ 기록기 info.txt)에 안 나간다.
#   N7 이 스크립트·AP 설정·넘기기 목록이 바뀌면(ap.sig) AP를 다시 띄운다. 채널은 드라이버가 옮기므로 sig에 안 넣는다.
#   N11 kpp0 IPv6 끔. dnsmasq는 kpp0에만, DHCP만(--port=0), 임대 파일은 /dev.
# NEMESIS mode=restart로 돈다. 끝나지 않는다(TERM을 받으면 원상 복구하고 끝남).
. /data/nemesis/apps/dn8.bridge/lib/common.sh

AIF=kpp0; SIF=wlan0; NET=192.168.77; APIP=$NET.1; T=177
APC=$W/ap.conf                   # ssid=, psk= (사용자 값, 차에만)
CONF=$C/hostapd.conf             # hostapd용(비밀번호가 들어 있어 600)
APF=/dev/.dn8-ap                 # AP가 떠 있으면 "ch <채널>"(브리지 서비스가 본다). /dev = 재부팅하면 비워짐
LEASES=/dev/.dn8ap.leases
DIN=/dev/.dn8ap.in               # dnsmasq의 stdin으로 줄 fifo(아래 ap_start의 설명)
HLOG=/dev/.dn8-hostapd.log
FWD0=/dev/.dn8-ap-fwd0           # AP를 처음 띄우기 전의 ip_forward 값(복구용)
HPID=$C/hostapd.pid; DPID=$C/dnsmasq.pid
RPA=/proc/net/rtl88x2bu
SELF_MD5=$($BB md5sum $P/svc/ap.sh 2>/dev/null | $BB cut -c1-32)
PKGV=$($BB grep -s '^package-version=' $P/NEMESIS.data | $BB cut -d= -f2)

blog "start pid $$ boot $(bootid) uptime $(up)"

ch_of() { $BB sed -n 's/.*cur_ch=\([0-9]*\).*/\1/p' $RPA/$1/rf_info 2>/dev/null | $BB head -1; }
hostapd_alive() { pidfile_alive $HPID $CONF; }
dnsmasq_alive() { pidfile_alive $DPID "interface=$AIF"; }
dq_ticks() { $BB awk '{ print $14 + $15 }' /proc/$DQP/stat 2>/dev/null; }   # dnsmasq가 쓴 CPU(1/100초)
ap_sig() { echo "$(bootid) $PKGV $SELF_MD5 $($BB md5sum $APC 2>/dev/null | $BB cut -c1-32) $AP_CH $AP_FWD"; }
# ---------- 우리 체인 ----------
# r9c(16번): 규칙을 바꾸는 iptables는 모두 ipt로. 12-02 16:53 AP 시작 때 다른 프로세스(netd 등)가 같은 표를 동시에 바꿔
# 커널이 EAGAIN("iptables: Try again.")을 돌려줬다. 그 명령은 통째로 안 들어간 것이라 같은 명령을 다시 해도 겹치지 않는다.
# "Try again"일 때만 0.2초 뒤 다시, 모두 5번까지. 차의 iptables 1.4.11.1에는 -w가 없다(붙이면 모든 명령이 실패).
# 돌려주는 값: 0 = 됨, 1 = 보통 실패(없는 것 지우기 등, 전과 같음. 출력은 전처럼 stderr로), 2 = 5번 내내 Try again.
# IPTQ(r9d, dnat_set만 씀): 1 = "5번 내내" 줄은 안 적음(dnat_set이 직접 적음), 2 = "ok on try" 줄도 안 적음(같은 실패가 되풀이되는 동안).
ipt_where() { _iwt=filter; [ "$1" = -t ] && { _iwt=$2; shift 2; }; echo "$_iwt $1 $2"; }   # 표·동작·체인만(주소는 안 적음)
ipt() {
  _ipn=1
  while :; do
    _ipo=$(iptables "$@" 2>&1) && { [ $_ipn -gt 1 ] && [ "$IPTQ" != 2 ] && blog "iptables: ok on try $_ipn ($(ipt_where "$@"))"; return 0; }
    case "$_ipo" in
      *"Try again"*) ;;
      *) [ -n "$_ipo" ] && echo "$_ipo" >&2; return 1 ;;
    esac
    [ $_ipn -ge 5 ] && { [ -n "$IPTQ" ] || blog "iptables: still 'Try again' after 5 tries ($(ipt_where "$@"))"; return 2; }   # IPTQ: 부른 쪽이 직접 적음(r9d)
    _ipn=$((_ipn + 1)); $BB usleep 200000
  done
}
jump_del() {   # 같은 점프가 여러 개 있어도 다 지움. 0 = 더 없음, 1 = Try again으로 다 못 지움(r9c)
  while :; do ipt "$@" 2>/dev/null; _jdr=$?; [ $_jdr = 0 ] || break; done   # (while 뒤의 $?는 조건 값이 아니라서 따로 받음)
  [ $_jdr = 1 ]
}
chain_new() {   # $1 = 표, $2 = 체인, $3 = 걸 순정 체인. 비운 채로 맨 앞에 점프 하나. 하나라도 안 되면 1
  ipt -t $1 -N $2 2>/dev/null; ipt -t $1 -F $2 || return 1
  jump_del -t $1 -D $3 -j $2 || return 1      # r9c: 옛 점프를 다 지웠을 때만 건다(점프 둘 방지)
  ipt -t $1 -I $3 1 -j $2 || return 1         # r9c: 전엔 확인 안 함(빠지면 체인이 안 걸림)
}
chain_del() { jump_del -t $1 -D $3 -j $2; ipt -t $1 -F $2 2>/dev/null; ipt -t $1 -X $2 2>/dev/null; }   # 실패해도 계속(다음 시작이 다시 정리)
rules_down() {
  chain_del nat dn8_pre PREROUTING; chain_del nat dn8_post POSTROUTING
  chain_del filter dn8_in INPUT; chain_del filter dn8_fwd FORWARD
  ip rule del pref 98 2>/dev/null; ip route flush table $T 2>/dev/null
  RSUB=; RGW=; DNC=; DNI=; DNFAIL=; DNITEM=; $BB rm -f /dev/.dn8-ap-dnat
  state_set nat off
}
rules_up() {   # AP를 띄우기 전에 한 번(N1: 막는 규칙이 맨 먼저, ip_forward는 맨 끝)
  rules_down
  # r9c: 모든 줄을 확인한다. 하나라도 안 되면 시작 실패 → 10초 뒤 통째로 다시(rules_down부터)
  chain_new filter dn8_fwd FORWARD || return 1
  ipt -A dn8_fwd -i $AIF -o $SIF -j ACCEPT || return 1
  ipt -A dn8_fwd -i $SIF -o $AIF -j ACCEPT || return 1
  ipt -A dn8_fwd -i $AIF -j DROP || return 1          # AP → wlan0 아닌 곳(rmnet 등)
  ipt -A dn8_fwd -o $AIF -j DROP || return 1          # wlan0 아닌 곳 → AP
  # P4: AP에서 유닛 자신으로 오는 것은 DHCP(67), 당근 상태(7705), 핑, 유닛이 연 연결의 답만 받고 나머지는 버린다
  # (INPUT 정책이 ACCEPT라 이게 없으면 AP에 붙은 기기가 0.0.0.0에 열린 순정 서비스에 다 닿는다)
  chain_new filter dn8_in INPUT || return 1
  ipt -A dn8_in -i $AIF -m state --state ESTABLISHED,RELATED -j ACCEPT || return 1
  ipt -A dn8_in -i $AIF -p udp --dport 67 -j ACCEPT || return 1
  ipt -A dn8_in -i $AIF -p udp --dport 7705 -j ACCEPT || return 1
  ipt -A dn8_in -i $AIF -p icmp -j ACCEPT || return 1
  ipt -A dn8_in -i $AIF -j DROP || return 1
  chain_new nat dn8_post POSTROUTING || return 1
  ipt -t nat -A dn8_post -s $NET.0/24 -o $SIF -j MASQUERADE || return 1
  chain_new nat dn8_pre PREROUTING || return 1
  # AP 대역 경로는 kpp0가 올라와야 들어간다(꺼져 있으면 "Network is down"). 새로 띄울 때는 ap_start가 ifconfig up 뒤에 다시 넣는다(r4)
  ip route replace $NET.0/24 dev $AIF table $T 2>/dev/null
  ip rule add from $NET.0/24 lookup $T pref 98
  [ -f $FWD0 ] || $BB cat /proc/sys/net/ipv4/ip_forward > $FWD0 2>/dev/null
  echo 1 > /proc/sys/net/ipv4/ip_forward
  RSUB=x; RGW=x
  return 0
}
# 포트 넘기기(N9): 핫스팟 쪽에서 유닛의 핫스팟 주소(-d, P5)로 온 것을 당근으로. 대상 = 브리지가 찾은 콤마(당근 상태 7705의 출발지)가 AP 대역에 있을 때.
# 당근 주소나 유닛의 핫스팟 주소(새 임대·대역 변경)가 바뀌면 비우고 다시 채운다.
# P6: all이면 핑도 당근이 답한다 → 유닛의 핫스팟 주소로 보낸 핑은 유닛이 살아 있다는 증거가 아니다(유닛 확인은 2323이나 state로).
# ap_fwd=all: 하나도 남김없이 전부(모든 프로토콜·포트, 유닛의 원격 셸 2323 포함. 12-02 결정).
#   그래서 당근이 AP에 붙어 있는 동안에는 핫스팟 쪽에서 유닛의 원격 셸(2323)에 못 들어간다.
#   (유닛이 연 연결의 답 — DNS, DHCP 연장, 브리지 — 은 conntrack이 돌려주므로 넘기기에 안 걸린다)
# ap_fwd=<목록>: "tcp:22 tcp:7000 udp:1234 icmp"처럼 적은 것만.
# r9c/r9d: iptables 결과를 가른다.
#   -F가 안 되면(1·2) 덧붙이지 않고 DNC/DNI를 x로 두어(어떤 값과도 다름) 다음 고리(5초)에 -F부터 다시.
#   -A가 2(5번 내내 Try again)면 같은 식으로 다음 고리에 다시(-F부터라 중복 없음).
#   -A가 1(iptables가 그 규칙을 거절, 예: 틀린 포트 번호)이면 그 항목만 건너뛰고 한 줄 적고, 나머지는 넣고 "했다"고 기억한다
#   (다음 주소 변화까지 다시 안 부름. r9b와 같은 결과). all 한 줄짜리도 같다.
#   같은 실패가 이어지는 동안 로그는 첫 번만(DNFAIL), 풀리면 한 줄. 5초마다 같은 줄이 쌓이지 않게(12-04).
dn_say() { [ "$1" = "$DNFAIL" ] || blog "$2"; DNFAIL=$1; }
dn_item() {   # 항목 하나에 대한 줄은 AP 한 번 뜬 동안 한 번만(DNITEM, rules_down이 비움). $1 = 항목, $2 = 글
  case " $DNITEM " in *" $1 "*) return 0 ;; esac
  DNITEM="$DNITEM $1"; blog "$2"
}
dnat_add() {   # $1 = 항목 이름(로그용, 주소 없음), 나머지 = iptables 인자
  _dna=$1; shift
  ipt "$@" 2>/dev/null; _dnr=$?
  case $_dnr in
    0) ;;
    2) _dnf=1 ;;
    *) dn_item "$_dna" "port forward: '$_dna' refused by iptables, skipped (the rest go in)" ;;
  esac
}
dnat_set() {   # $1 = 당근 주소, $2 = 유닛의 wlan0 주소(둘 중 하나라도 비면 지움)
  IPTQ=1; [ -n "$DNFAIL" ] && IPTQ=2
  ipt -t nat -F dn8_pre 2>/dev/null; _dnr=$?
  if [ $_dnr != 0 ]; then
    IPTQ=; DNC=x; DNI=x; $BB rm -f /dev/.dn8-ap-dnat
    dn_say F$_dnr "port forward: could not clear the list (rc $_dnr) -> again every round, logged once while it lasts"; return 1
  fi
  DNC=$1; DNI=$2; _dnf=0
  if [ -n "$DNC" ] && [ -n "$DNI" ]; then
    if [ "$AP_FWD" = all ]; then
      dnat_add all -t nat -A dn8_pre -i $SIF -d $DNI -j DNAT --to-destination $DNC
    else
      for _e in $AP_FWD; do
        case "$_e" in
          icmp) dnat_add icmp -t nat -A dn8_pre -i $SIF -p icmp -d $DNI -j DNAT --to-destination $DNC ;;
          tcp:[0-9]*|udp:[0-9]*) dnat_add "$_e" -t nat -A dn8_pre -i $SIF -p ${_e%%:*} --dport ${_e#*:} -d $DNI -j DNAT --to-destination $DNC ;;
          *) dn_item "$_e" "port forward: '$_e' in ap_fwd not understood, skipped" ;;
        esac
      done
    fi
    IPTQ=
    if [ $_dnf = 1 ]; then
      DNC=x; DNI=x; $BB rm -f /dev/.dn8-ap-dnat
      dn_say A2 "port forward: a rule still got 'Try again' after 5 tries -> again every round, logged once while it lasts"; return 1
    fi
    blog "port forward: $DNI on $SIF -> comma $DNC ($AP_FWD)"
  else IPTQ=; DNC=; DNI=; fi
  [ -n "$DNFAIL" ] && { blog "port forward: list set again after the earlier failure ($DNFAIL)"; DNFAIL=; }
  echo "$DNC $DNI" > /dev/.dn8-ap-dnat
}
# 핫스팟 쪽 길(고리마다): 핫스팟 대역은 늘 통하게, 당근 인터넷은 핫스팟 공유기로. 핫스팟이 없으면 AP만.
routes_sync() {
  _sub=; _gw=
  # r5: 핫스팟에 실제로 붙어 있을 때만(wlan0 operstate up). 끊겨도 lease 파일은 남아 있어(12-02 차) 그것만 보면 죽은 default가 남았다
  if [ -s $W/lease ] && [ "$($BB cat /sys/class/net/$SIF/operstate 2>/dev/null)" = up ]; then
    set -- $($BB cat $W/lease); _gw=$2
    _sub=$(ip route show table main dev $SIF 2>/dev/null | $BB awk '/scope link/ && $1 ~ /\// { print $1; exit }')
  fi
  # r5: 기억해 둔 값이 아니라 표 177의 실제 내용과 맞춘다. wlan0 주소가 지워지면(재접속 때 deconfig) 커널이 표 177의 wlan0 경로를
  # 다 지우는데, 같은 주소·공유기로 다시 붙으면 기억한 값과 같아 다시 넣지 않았다(12-02 차: 표 177에 AP 대역만 남음)
  _t=$(ip route show table $T 2>/dev/null)
  case "$_t" in
    *"$NET.0/24 dev $AIF"*) ;;
    *) if ip route replace $NET.0/24 dev $AIF table $T 2>/dev/null; then blog "routing: AP route was missing in table $T -> added again"
       else _sub=; _gw=; say "routing: AP route missing in table $T and cannot be added -> no hotspot routes (AP only)"; fi ;;
  esac
  [ -n "$_gw" ] && case "$_t" in *"default via $_gw dev $SIF"*) ;; *) RGW=x ;; esac
  [ -n "$_sub" ] && case "$_t" in *"$_sub dev $SIF"*) ;; *) RSUB=x ;; esac
  [ "$_sub $_gw" = "$RSUB $RGW" ] && return 0
  [ -n "$RSUB" ] && [ "$RSUB" != x ] && ip route del $RSUB dev $SIF table $T 2>/dev/null
  ip route del default table $T 2>/dev/null
  [ -n "$_sub" ] && ip route replace $_sub dev $SIF table $T
  [ -n "$_gw" ] && ip route replace default via $_gw dev $SIF table $T
  RSUB=$_sub; RGW=$_gw
  if [ -n "$_gw" ]; then state_set nat on; blog "routing: AP $NET.0/24 <-> hotspot ${_sub:-?} on $SIF, comma internet via $_gw"
  else state_set nat off; blog "routing: no hotspot -> AP only"; fi
}
# ---------- hostapd·dnsmasq ----------
proc_kill() {   # pid 파일의 것 + 명령줄이 맞는 짝 없는 것(시험 때 손으로 띄운 것 포함)
  pidfile_kill $DPID "interface=$AIF"; pidfile_kill $HPID $CONF
  for _p in $($BB grep -s -l -E "[h]ostapd|[d]nsmasq" /proc/[0-9]*/cmdline 2>/dev/null | $BB cut -d/ -f3); do
    case "$($BB tr '\0' ' ' < /proc/$_p/cmdline 2>/dev/null)" in
      *hostapd*$CONF*|*hostapd*/data/misc/wifi/dn8ap.conf*|*dnsmasq*--interface=$AIF*) kill $_p 2>/dev/null && blog "stopped AP process $_p" ;;
    esac
  done
}
ap_stop() {   # $1 = 까닭. N3 원상 복구
  proc_kill
  rules_down
  [ -f $FWD0 ] && { $BB cat $FWD0 > /proc/sys/net/ipv4/ip_forward; $BB rm -f $FWD0; }
  [ -e /sys/class/net/$AIF ] && $BB ifconfig $AIF down 2>/dev/null
  $BB rm -f $APF $LEASES $DIN $C/ap.sig /data/misc/wifi/dn8ap.conf
  [ -n "$APUP" ] && { blog "AP down ($1)"; toast_once apdown "동글 AP 꺼짐 ($1)"; }
  APUP=; state_set ap "down"; state_set ap_clients ""
}
ap_conf_read() {   # $W/ap.conf → APS, APK. 틀리면 1
  APS=; APK=
  [ -s $APC ] || return 1
  APS=$($BB sed -n 's/^ssid=//p' $APC | $BB head -1); APK=$($BB sed -n 's/^psk=//p' $APC | $BB head -1)
  case "$APS$APK" in *'"'*|*"'"*|*\\*) return 1 ;; esac
  [ -n "$APS" ] && [ ${#APS} -le 32 ] && [ ${#APK} -ge 8 ] && [ ${#APK} -le 63 ]
}
pick_ch() {   # N10: 핫스팟에 붙어 있으면 그 채널, 아니면 마지막 핫스팟 채널, 아니면 ap_channel
  _c=
  [ "$($BB cat /sys/class/net/$SIF/operstate 2>/dev/null)" = up ] && _c=$(ch_of $SIF)
  case "$_c" in ''|0|*[!0-9]*) _c=$($BB cat $C/ap.ch 2>/dev/null) ;; esac
  case "$_c" in ''|0|*[!0-9]*) _c=$AP_CH ;; esac
  echo $_c
}
ap_start() {   # 0 = 떴음, 1 = 실패(다시 해 봄), 2 = 설정이 틀림(설정이 바뀔 때까지 기다림)
  [ -s $APC ] || { APFAIL="no $APC (ssid=, psk=): put it in once on the car"; APNC=1; return 2; }
  ap_conf_read || { APFAIL="bad $APC (ssid=, psk= 8..63, no quotes)"; return 2; }
  _ch=$(pick_ch)
  case "$_ch" in *[!0-9]*) APFAIL="bad channel $_ch"; return 2 ;; esac
  if [ "$_ch" -gt 14 ]; then _hm=a; else _hm=g; fi
  bootid > $C/ap.trying; sync                                  # N4
  proc_kill
  rules_up || { APFAIL="iptables"; return 1; }                 # N1: 막는 규칙 → ip_forward, 그 뒤에 hostapd
  umask 077
  $BB printf 'interface=%s\ndriver=nl80211\nssid=%s\nchannel=%s\nhw_mode=%s\nieee80211n=1\nmax_num_sta=5\nignore_broadcast_ssid=0\nwpa=2\nwpa_key_mgmt=WPA-PSK\nrsn_pairwise=CCMP\nwpa_passphrase=%s\n' \
    $AIF "$APS" $_ch $_hm "$APK" > $CONF
  umask 022
  # hostapd는 뜨자마자 wifi(1010)로 권한을 낮춘다 → root 600이면 못 읽고 아무 말 없이 rc 1(12-02 차, logcat "Could not open configuration file").
  # 그래서 wifi 소유 600(다른 사용자는 못 읽음은 그대로)
  chown 1010:1010 $CONF
  echo 0 > /proc/sys/net/ipv6/conf/$AIF/accept_ra 2>/dev/null
  echo 1 > /proc/sys/net/ipv6/conf/$AIF/disable_ipv6 2>/dev/null
  $BB ifconfig $AIF $APIP netmask 255.255.255.0 up
  $BB setsid /system/bin/hostapd $CONF > $HLOG 2>&1 < /dev/null &
  echo "$! $(bootid)" > $HPID
  sleep 4
  $BB ifconfig $AIF $APIP netmask 255.255.255.0 up
  ip route replace $NET.0/24 dev $AIF table $T   # 유닛 → AP 대역(당근)의 답이 표 177의 기본 경로(핫스팟)로 새지 않게(r4)
  hostapd_alive || { APFAIL="hostapd ended: $($BB tail -2 $HLOG 2>/dev/null | $BB tr '\n' '|' | $BB cut -c1-120)"; return 1; }
  $BB rm -f $LEASES
  # Android의 dnsmasq는 netd의 명령을 stdin으로 받게 되어 있어 select에 늘 fd 0을 넣는다. stdin이 /dev/null이면 select가 곧바로
  # 돌아오고 read는 0을 주므로 쉬지 않고 돌아 core 하나를 다 쓴다(12-06 주행 중 99%). 읽기와 쓰기로 연 빈 fifo를 주면
  # 쓰는 쪽이 자기 자신이라 EOF가 없고 읽을 것도 없어 select가 제대로 기다린다. fifo를 못 만들거나 못 열면 예전대로 띄우고 기록에 남긴다.
  # 열리는지는 subshell에서 먼저 본다. 열 수 없는 fifo를 바로 물리면 dnsmasq가 뜨지도 못해 AP가 안 뜬다.
  [ -p $DIN ] || { $BB rm -f $DIN; $BB mkfifo $DIN 2>/dev/null || $BB mknod $DIN p 2>/dev/null; $BB chmod 600 $DIN 2>/dev/null; }
  _da="--interface=$AIF --keep-in-foreground --no-resolv --no-poll --dhcp-authoritative --port=0 --pid-file --bind-interfaces"
  _da="$_da --dhcp-range=$NET.100,$NET.150,255.255.255.0,12h --dhcp-option=3,$APIP --dhcp-option=6,8.8.8.8,1.1.1.1 --dhcp-leasefile=$LEASES"
  DQF=
  if [ -p $DIN ] && ( : <> $DIN ) 2>/dev/null; then
    DQF=1
    $BB setsid /system/bin/dnsmasq $_da > /dev/null 2>&1 <> $DIN &
  else
    blog "dnsmasq: no usable fifo for stdin ($DIN) -> started with /dev/null (it will use a full core)"
    $BB setsid /system/bin/dnsmasq $_da > /dev/null 2>&1 < /dev/null &
  fi
  echo "$! $(bootid)" > $DPID
  sleep 2
  dnsmasq_alive || { APFAIL="dnsmasq ended"; return 1; }
  # 띄운 것의 stdin이 정말 그 fifo인지 보고, 60초 뒤에 CPU를 한 번 보게 적어 둔다(아래 고리)
  DQP=$($BB cat $DPID 2>/dev/null); DQP=${DQP%% *}; DQT=$(dq_ticks); DQU=$(up); DQC=1
  if [ -n "$DQF" ]; then
    _dqi=$($BB readlink /proc/$DQP/fd/0 2>/dev/null)
    [ "$_dqi" = "$DIN" ] || blog "dnsmasq: stdin is '$_dqi', not the fifo $DIN"
  fi
  APCH=$_ch; echo "ch $_ch" > $APF; APUP=$(up); APFAIL=
  ap_sig > $C/ap.sig
  state_set ap up; state_set ap_ch $_ch; state_set ap_fail ""
  blog "AP up on $AIF ch $_ch"
  toast_once apup "동글 AP 켜짐 (채널 $_ch)"
  return 0
}

# ---------- N4: AP를 띄우다 부팅이 끝난 일이 두 번 이어졌는가 ----------
AP_OFF=0
if [ -f $C/ap.trying ]; then
  if [ "$($BB cat $C/ap.trying)" != "$(bootid)" ]; then
    _n=$(( $($BB cat $C/ap.crash 2>/dev/null || echo 0) + 1 )); echo $_n > $C/ap.crash
    blog "AP: previous boot ended while starting the AP ($_n in a row)"
  fi
  $BB rm -f $C/ap.trying; sync
else
  _n=$($BB cat $C/ap.crash 2>/dev/null || echo 0); [ "$_n" = 1 ] && echo 0 > $C/ap.crash
fi
if [ "$($BB cat $C/ap.crash 2>/dev/null || echo 0)" -ge 2 ]; then
  AP_OFF=1; state_set ap disabled; state_set ap_fail "two boots in a row ended while starting the AP"
  blog "FAULT: two boots in a row ended while starting the AP -> AP auto start off (to re-enable: rm /data/nemesis/dn8/ap.crash)"
  toast "동글 AP를 껐습니다(AP를 띄우다 재부팅 2번). 핫스팟으로는 계속 됩니다"
fi

# 정지 신호를 받으면 원상 복구(N3). 단 그사이 새 서비스가 떠서 주인이 바뀌었으면(업데이트·재시작) 새 것의 AP를 건드리지 않는다
echo $$ > $C/ap.owner
trap '[ "$($BB cat $C/ap.owner 2>/dev/null)" = $$ ] && ap_stop "service stopped"; exit 0' TERM INT
boot_wait
APUP=; APB=10; LASTLOG=; RSUB=; RGW=; DNC=; DNI=; DQP=; DQT=; DQU=; DQC=; DQF=
say() { [ "$1" != "$LASTLOG" ] && { blog "$1"; LASTLOG=$1; }; }
# 서비스만 다시 뜬 경우(같은 부팅): 같은 설정의 hostapd·dnsmasq가 살아 있으면 이어받는다(당근이 안 끊기게). 규칙은 비우고 다시 넣는다.
cfg_load
if [ $AP_OFF = 0 ] && hostapd_alive && dnsmasq_alive && [ -e /sys/class/net/$AIF ] && [ "$($BB cat $C/ap.sig 2>/dev/null)" = "$(ap_sig)" ]; then
  if rules_up; then
    APCH=$(ch_of $AIF); APUP=$(up); echo "ch ${APCH:-?}" > $APF
    blog "AP already running (ch ${APCH:-?}) -> kept"; state_set ap up
  fi
fi

while :; do
  cfg_load
  if [ "$ENABLED" != 1 ] || [ "$AP" != 1 ] || [ $AP_OFF = 1 ]; then
    [ -n "$APUP" ] && ap_stop "off in config"
    [ $AP_OFF = 1 ] && say "AP auto start is off (rm /data/nemesis/dn8/ap.crash to re-enable)" || { say "AP off in config"; state_set ap off; }
    sleep 30; continue
  fi
  if [ ! -e /sys/class/net/$AIF ]; then
    # 동글이 빠졌거나, 지금 올라와 있는 드라이버에 AP가 없음(설치 뒤 첫 재부팅 전)
    [ -n "$APUP" ] && ap_stop "kpp0 gone"
    if [ -e /sys/class/net/$SIF ]; then say "no $AIF next to $SIF: the loaded dongle driver has no AP (old driver until the next boot?)"; state_set ap no-kpp0
    else say "waiting for the dongle"; state_set ap no-dongle; fi
    sleep 5; continue
  fi
  _why=
  if [ -n "$APUP" ]; then
    if ! hostapd_alive || ! dnsmasq_alive; then _why="hostapd or dnsmasq ended"
    elif [ "$($BB cat $C/ap.sig 2>/dev/null)" != "$(ap_sig)" ]; then _why="AP program or settings changed"; fi
    [ -n "$_why" ] && ap_stop "$_why"
  fi
  if [ -z "$APUP" ]; then
    LASTLOG=; [ -n "$_why" ] && blog "AP: restarting ($_why)"
    ap_start; _rc=$?
    if [ $_rc != 0 ]; then
      if [ -n "$APNC" ]; then APNC=; say "AP: $APFAIL"; state_set ap no-conf; sleep 30; continue; fi
      blog "AP: start failed: $APFAIL"; _af=$APFAIL; ap_stop "start failed"; state_set ap start-failed; state_set ap_fail "$_af"   # _f는 state_set이 씀(r4)
      $BB rm -f $C/ap.trying
      if [ $_rc = 2 ]; then sleep 60; continue; fi
      blog "AP: retry in ${APB}s"; sleep $APB; APB=$(( APB * 3 )); [ $APB -gt 300 ] && APB=300
      continue
    fi
    APB=10
  fi
  # 떠서 60초 버티면 N4 표시를 지운다
  [ -f $C/ap.trying ] && [ $(( $(up) - APUP )) -ge 60 ] && $BB rm -f $C/ap.trying
  # dnsmasq가 헛도는지: 뜬 지 60초가 지나면 한 번만 CPU를 본다. core 하나의 50%를 넘으면 기록에 한 줄 남기고, 다시 띄우지는 않는다
  if [ -n "$DQC" ] && [ $(( $(up) - DQU )) -ge 60 ]; then
    _dqt=$(dq_ticks); _dqe=$(( $(up) - DQU )); DQC=
    [ -n "$_dqt" ] && [ -n "$DQT" ] && [ $(( (_dqt - DQT) / _dqe )) -ge 50 ] && \
      blog "dnsmasq: used $(( (_dqt - DQT) / _dqe ))% of a core in its first $_dqe s (stdin $($BB readlink /proc/$DQP/fd/0 2>/dev/null))"
  fi
  routes_sync
  _cm=$(state_get comma); case "$_cm" in $NET.*) ;; *) _cm= ;; esac
  _ui=; [ -s $W/lease ] && { set -- $($BB cat $W/lease); _ui=$1; }
  [ -z "$_cm" ] || [ -z "$_ui" ] && { _cm=; _ui=; }
  [ "$_cm $_ui" != "$DNC $DNI" ] && dnat_set "$_cm" "$_ui"
  # N10: 핫스팟 채널을 적어 둔다. 드라이버가 AP를 끌고 가면 한 줄
  if [ "$($BB cat /sys/class/net/$SIF/operstate 2>/dev/null)" = up ]; then
    _h=$(ch_of $SIF); state_set hs_ch "$_h"
    [ -n "$_h" ] && [ "$_h" != 0 ] && [ "$_h" != "$($BB cat $C/ap.ch 2>/dev/null)" ] && echo $_h > $C/ap.ch
  else state_set hs_ch ""; fi
  _c=$(ch_of $AIF)
  if [ -n "$_c" ] && [ "$_c" != "$APCH" ]; then
    blog "AP channel $APCH -> $_c (follows the hotspot)"; APCH=$_c; echo "ch $_c" > $APF; state_set ap_ch $_c
  fi
  # N13: AP에 붙은 기기 수(kpp0 쪽 ARP가 완성된 것)
  state_set ap_clients "$($BB awk -v i=$AIF '$6 == i && $3 == "0x2"' /proc/net/arp 2>/dev/null | $BB wc -l | $BB tr -d ' ')"
  sleep 5
done
