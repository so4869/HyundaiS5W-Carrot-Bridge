#!/system/bin/sh
# dn8.bridge 공용 함수. svc/*.sh 가 맨 위에서 . 으로 읽는다.
export PATH=/sbin:/vendor/bin:/system/sbin:/system/bin:/system/xbin
BB=/system/bin/busybox
[ -x $BB ] || BB=/system/xbin/busybox
P=/data/nemesis/apps/dn8.bridge      # 패키지(업데이트 때 바뀜)
C=/data/nemesis/dn8                   # 설정·상태(업데이트해도 남음)
W=/data/nemesis/wifi                  # 핫스팟 정보·wpa·dhcp·원격 셸 토큰(USB 스크립트와 같이 씀)
mkdir -p $C $W

up() { read _u _r < /proc/uptime; echo ${_u%%.*}; }
bootid() { $BB cat /proc/sys/kernel/random/boot_id 2>/dev/null; }
loaded() { $BB grep -q "^$1 " /proc/modules; }
# 상태가 바뀔 때만 한 줄. 출력은 NEMESIS가 /data/nemesis/logs/dn8.bridge/<서비스>.log 로 모은다.
blog() { echo "$($BB date '+%m-%d %H:%M:%S') $*"; }
toast() { am broadcast -a com.hkmc.intent.action.TOAST -e com.hkmc.intent.extra.TOAST_MESSAGE "$1" --ez com.hkmc.intent.extra.TOAST_POPUPSHOWING true >/dev/null 2>&1 & }
# 같은 토스트는 5분에 한 번까지(키별)
toast_once() {
  _k=/dev/.dn8-toast-$1; _now=$(up)   # /dev는 재부팅하면 비워짐
  if [ -f $_k ] && [ $(( _now - $($BB cat $_k 2>/dev/null || echo 0) )) -lt 300 ]; then return 0; fi
  echo $_now > $_k; toast "$2"
}

# 설정 읽기: /data/nemesis/dn8/config (key=value). 없거나 빈 값은 기본값.
cfg_load() {
  ENABLED=1; REMOTE=1; SCHOOL_CAP=40; UNKNOWN_LIMIT=0; COMMA_IP=auto; DEBUG=0; FILL=1; FILL_MAX=60; TILES=/data/nemesis/dn8/tiles; HUB=1; CONFLICT=chain
  [ -f $C/config ] || return 0
  while IFS='=' read _k _v; do
    _v=${_v%%#*}; _v=$(echo $_v)
    case "$_k" in
      enabled) [ -n "$_v" ] && ENABLED=$_v ;;
      remote) [ -n "$_v" ] && REMOTE=$_v ;;
      school_cap) [ -n "$_v" ] && SCHOOL_CAP=$_v ;;
      unknown_limit) [ -n "$_v" ] && UNKNOWN_LIMIT=$_v ;;
      comma_ip) [ -n "$_v" ] && COMMA_IP=$_v ;;
      debug) [ -n "$_v" ] && DEBUG=$_v ;;
      fill) [ -n "$_v" ] && FILL=$_v ;;
      fill_max) [ -n "$_v" ] && FILL_MAX=$_v ;;
      tiles) [ -n "$_v" ] && TILES=$_v ;;
      hub) [ -n "$_v" ] && HUB=$_v ;;
      conflict) [ -n "$_v" ] && CONFLICT=$_v ;;
    esac
  done < $C/config
}

# 상태 파일: 브리지 → 원격 셸, 사람이 볼 때. key=value 몇 줄.
state_set() {
  _f=$C/state; touch $_f
  $BB grep -v "^$1=" $_f > $_f.tmp 2>/dev/null; echo "$1=$2" >> $_f.tmp; mv $_f.tmp $_f
}
state_get() { $BB sed -n "s/^$1=//p" $C/state 2>/dev/null | $BB head -1; }

# 우리가 이번 부팅에 띄운 프로세스만 끈다(지난 부팅의 번호는 다른 프로그램일 수 있음)
pidfile_kill() {   # $1 = pid 파일("pid bootid"), $2 = 명령줄에 들어 있어야 할 글자
  [ -f "$1" ] || return 0
  _pk=$($BB cat "$1"); _pid=${_pk%% *}; _bid=${_pk#* }
  [ "$_bid" = "$(bootid)" ] && $BB grep -q "$2" /proc/$_pid/cmdline 2>/dev/null && kill $_pid 2>/dev/null
  $BB rm -f "$1"
  return 0
}
pidfile_alive() {
  [ -f "$1" ] || return 1
  _pk=$($BB cat "$1"); _pid=${_pk%% *}; _bid=${_pk#* }
  [ "$_bid" = "$(bootid)" ] && $BB grep -q "$2" /proc/$_pid/cmdline 2>/dev/null
}
# 부팅 대기: 안드로이드 부팅 완료(sys.boot_completed=1) 뒤 3초(11-30 결정). 예전엔 uptime 90초 고정이었는데
# 차에서 부팅 완료가 15초라 드라이버가 99초에야 올라갔다. 서비스만 다시 뜬 경우는 이미 1이라 3초만 기다린다.
boot_wait() { while [ "$(getprop sys.boot_completed 2>/dev/null)" != 1 ]; do sleep 1; done; sleep 3; }
