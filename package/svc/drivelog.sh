#!/system/bin/sh
# dn8.bridge / drivelog 서비스 (0.3.1, 개발용 상세 주행 기록, 12-01 제안, 설계 G1~G10).
# 허브 뒤 SSD(USB 저장장치)에 상세 logcat을 바로 기록한다. 저장장치가 없거나 표시 폴더가 없으면 아무것도 기록하지 않는다.
#   G1 동의 표시: 마운트된 볼륨의 맨 위에 dn8log 폴더가 이미 있을 때만 쓴다(음악·설치용 USB에는 절대 안 씀).
#   G2 브리지와 완전히 따로: 파이프를 같이 쓰지 않는다. 이 서비스가 멈추거나 죽어도 브리지는 모른다.
#   G3 기록: logcat -v threadtime -f <세션>/logcat.txt -r <KB> -n <개수> [-s <꼬리표>] (logcat 자체의 파일 돌리기, awk 없음)
#   G4 세션 폴더: dn8log/<YYYYMMDD-HHMMSS>-<boot_id 앞 8자>/. 같은 부팅에서도 다시 마운트되면 새 세션.
#   G5 60초마다(그리고 멈출 때) 브리지 기록·디버그·조회 통계·udpsend 상태·한 줄 정보를 세션 폴더로 복사(핫스팟 정보는 절대 안 넣음).
#      브리지 디버그 파일은 지금처럼 /data에 쓴다(SSD로 돌리지 않음: awk가 줄마다 닫으므로 USB가 멈추면 파이프가 멈춘다).
#   G6 기록 중 30초마다 sync.
#   G7 건강: logcat이 죽거나, 브리지 logcat은 살아 있는데 기록이 60초 동안 안 늘면 멈추고 fault=drivelog-stalled, 60초 뒤 다시.
#      빠지면(마운트 해제) 조용히 멈춤. 알림은 부팅당 한 번 "주행 기록 시작 → SSD".
#   G8(12-01 결정) 자동 지우기 없음. 볼륨의 남은 공간이 전체의 5% 아래면 기록만 멈추고(drivelog=full) 아무것도 지우지 않는다.
#      공간이 다시 생기면(PC로 백업하고 지우면) 새 세션으로 이어서 기록.
#   내부 기록 옮기기(12-01 결정): SSD가 있으면 헤드유닛 안에 쌓인 브리지 기록·통계를 SSD로 옮기고, md5가 같은 것을 확인한 뒤에만
#      헤드유닛에서 지운다. SSD가 없으면 브리지는 지금처럼 헤드유닛 안에 쓴다(이 서비스는 아무것도 안 함).
#      - 닫힌 파일(bridge_dbg.old, 예전 USB 스크립트의 내부 기록 sessions/*)은 그대로 옮긴다.
#      - 브리지가 덧붙여 쓰는 파일(bridge_dbg.txt, limit_stat.log)은 먼저 이름을 바꿔(같은 폴더 안 mv = 한 번에) 떼어 낸 뒤 옮긴다.
#        브리지 awk·bridge.sh는 줄마다 >>로 열고 닫으므로, 다음 줄은 새 파일에 쓰여 빠지는 줄이 없다.
#      - NEMESIS가 쓰는 서비스 로그(logs/dn8.bridge/*.log)는 파일을 열어 둔 채 쓰는지 아직 모르므로 복사만 한다(옮기지 않음).
#      - 해시 확인이 증명하는 것(J5): sync 뒤 복사본을 다시 읽어 원본과 같았다는 것. 파일 시스템을 거쳐 읽으므로(아마 페이지 캐시)
#        플래시에 실제로 쓰인 바이트까지 증명하지는 않는다. 캐시를 비워 강제하지 않는다(내비에 영향).
#      - 처음 옮길 때 예전 내부 기록이 많으면 USB 2.0 속도로 한동안 복사한다. 이 서비스 안의 일이라 브리지와는 상관없다.
# 설정: drivelog=1|0 (기본 1, 그래도 G1 표시가 있어야), drivelog_tags=<꼬리표 목록>|all, drivelog_mb(세션 상한, 기본 1008),
#       drivelog_internal=0|1(기본 0, 12-01 결정: SSD가 없을 때 헤드유닛 안에 상세 기록할지. 1이면 /data/nemesis/dn8/dlint/에
#       drivelog_internal_mb(기본 256MB, 돌려 쓰기) 상한으로 쓰고, /data 남은 공간 300MB 미만이면 멈춤. SSD가 꽂히면 SSD로 바꿔 쓰고
#       헤드유닛 안 기록은 파일마다 md5 확인 후 SSD로 옮긴다).
. /data/nemesis/apps/dn8.bridge/lib/common.sh

DPID=/dev/.dn8-drivelog.pid     # /dev = 메모리(재부팅하면 비워짐)
blog "start pid $$"

dl_vol() {   # 출력: 표시 폴더가 있는 rw vfat 볼륨의 맨 위 경로(첫 번째 것)
  while read _d _m _t _o _x; do
    case "$_m" in /mnt/media_rw/*) ;; *) continue ;; esac
    case "$_t" in vfat|exfat|texfat|tntfs|ntfs*|fuseblk) ;; *) continue ;; esac
    case "$_o" in rw*) ;; *) continue ;; esac
    [ -d "$_m/dn8log" ] && { echo "$_m"; return 0; }
  done < /proc/mounts
  return 1
}
dl_alive() { [ -f $DPID ] && _p=$($BB cat $DPID) && [ -d /proc/$_p ] && $BB grep -q logcat /proc/$_p/cmdline 2>/dev/null; }
dl_stop() {   # $1 = 까닭
  if [ -f $DPID ]; then _p=$($BB cat $DPID); [ -d /proc/$_p ] && kill $_p 2>/dev/null; rm -f $DPID; fi
  [ -n "$SES" ] && [ -d "$SES" ] && { [ "$MODE" = ssd ] && dl_copy all; echo "$($BB date '+%m-%d %H:%M:%S') stop: $1" >> $SES/info.txt; sync; }
  [ -n "$SES" ] && blog "drivelog: stopped ($1) $SES"
  SES=; state_set drivelog off
}
dl_copy() {   # G5: 세션 폴더로 복사(실패해도 그만). $1 = all 이면 브리지 디버그 파일도(H2: 그것들은 최대 2MB라 5분마다와 멈출 때만)
  [ -n "$SES" ] && [ -d "$SES" ] || return 0
  _l="/data/nemesis/logs/dn8.bridge/bridge.log $C/limit_stat $C/limit_stat.log $C/state /dev/.dn8-udp.state"
  [ "$1" = all ] && dl_migrate
  for _f in $_l; do
    [ -f $_f ] && $BB cp $_f $SES/${_f##*/} 2>/dev/null
  done
}
dl_info() {
  {
    echo "start: $($BB date '+%Y-%m-%d %H:%M:%S') uptime $(up) boot $(bootid)"
    echo "package: $($BB grep -s '^package-version=' $P/NEMESIS.data)"
    echo "bridge awk md5: $($BB md5sum $P/bin/bridge.awk 2>/dev/null | $BB cut -c1-32)"
    echo "tiles: $TILES"
    echo "tags: $DL_TAGS  rotate: ${DL_KB}KB x $DL_N"
    echo "config:"; $BB grep -v -E '^\s*(#|$)' $C/config 2>/dev/null
  } > $SES/info.txt 2>/dev/null
}
dl_full() {   # 0 = 남은 공간이 전체의 5% 미만(멈춰야 함). busybox df -k: 이름 1K-blocks Used Available Use% Mounted
  # 장치 이름이 길면 busybox df가 두 줄로 나누므로 마지막 줄을 끝에서부터 센다: 전체 = $(NF-4), 남음 = $(NF-2)
  set -- $($BB df -k "$1" 2>/dev/null | $BB awk 'END { print $(NF-4), $(NF-2) }')
  [ -n "$2" ] && [ "$1" -gt 0 ] 2>/dev/null || return 1
  # 차의 sh는 32비트 산술: KB x 100은 125GB에서 넘친다(12-02 실차에서 "5% 미만"으로 잘못 멈춤). MB로 바꿔 비교한다.
  [ $(( $2 / 1024 * 100 )) -lt $(( $1 / 1024 * 5 )) ]
}
dl_lowdata() {   # 0 = /data 남은 공간이 INT_MINFREE_MB 미만
  set -- $($BB df -k /data 2>/dev/null | $BB awk 'END { print $(NF-2) }')
  [ -n "$1" ] && [ "$1" -lt $(( INT_MINFREE_MB * 1024 )) ] 2>/dev/null
}
dl_mv1() {   # $1 = 우리가 떼어 낸 .mig 파일(브리지가 더는 못 건드림), $2 = 목적지. md5가 같으면 그 .mig만 지운다. 0 = 옮김
  [ -f "$1" ] || return 1
  case "$1" in "$C"/*.mig.*) ;; *) blog "drivelog: refuse to move '$1' (not a .mig file)"; return 1 ;; esac
  $BB cp "$1" "$2" 2>/dev/null || return 1
  sync
  _a=$($BB md5sum "$1" 2>/dev/null | $BB cut -c1-32); _b=$($BB md5sum "$2" 2>/dev/null | $BB cut -c1-32)
  if [ -n "$_a" ] && [ "$_a" = "$_b" ]; then rm -f "$1"; return 0; fi
  blog "drivelog: move ${1##*/} md5 mismatch ($_a vs $_b), kept on the head unit (the SSD copy is kept as .md5bad)"; mv "$2" "$2.md5bad" 2>/dev/null; return 1
}
dl_migrate() {   # 헤드유닛 안에 쌓인 브리지 기록·통계를 SSD로(12-01 결정, J1~J3)
  [ -n "$SES" ] && [ -d "$SES" ] || return 0
  _M=$SES/moved; mkdir -p $_M 2>/dev/null || return 0
  _ts=$($BB date '+%m%d-%H%M%S')-$(up); _n=0
  # J1: 브리지 쪽이 쓰거나 이름을 바꿀 수 있는 파일은 모두 먼저 같은 폴더 안에서 고유한 이름으로 떼어 낸다(mv = 한 번에).
  #     bridge.sh의 돌리기(mv bridge_dbg.txt bridge_dbg.old)가 복사 중인 파일을 바꿔치기할 수 없게 한다.
  for _f in $C/bridge_dbg.txt $C/bridge_dbg.old $C/limit_stat.log; do
    [ -s "$_f" ] || continue
    _g="$_f.mig.$_ts"
    [ -e "$_g" ] && { blog "drivelog: $_g already exists, not renaming"; continue; }   # J2
    mv "$_f" "$_g" 2>/dev/null || continue
  done
  for _g in $C/*.mig.*; do
    [ -f "$_g" ] || continue
    dl_mv1 "$_g" "$_M/${_g##*/}" && _n=$((_n + 1))
  done
  # 예전 USB 스크립트가 헤드유닛 안에 남긴 기록 폴더(done 표시가 있는 것만). 12-01 결정: 파일마다 복사 → md5가 같은 파일만
  # 헤드유닛에서 지우고, 다른 파일은 남긴다. 폴더가 비면 그 폴더도 지운다(전체 경로 확인 후, sessions 폴더 자체는 절대 아님).
  for _d in /data/nemesis/drivelog/sessions/*; do
    [ -d "$_d" ] && [ -f "$_d/done" ] || continue
    echo "$_d" | $BB grep -qE '^/data/nemesis/drivelog/sessions/[0-9]{4}-[0-9]{6}$' || continue
    _t="$_M/sessions/${_d##*/}"; mkdir -p "$_t" 2>/dev/null || continue
    _bad=0
    for _f in "$_d"/*; do
      [ -f "$_f" ] || continue
      [ "${_f##*/}" = done ] && continue          # done 표시는 마지막에
      $BB cp "$_f" "$_t/${_f##*/}" 2>/dev/null; sync
      if [ "$($BB md5sum "$_f" 2>/dev/null | $BB cut -c1-32)" = "$($BB md5sum "$_t/${_f##*/}" 2>/dev/null | $BB cut -c1-32)" ]; then
        rm -f "$_f"; _n=$((_n + 1))
      else
        _bad=$((_bad + 1)); mv "$_t/${_f##*/}" "$_t/${_f##*/}.md5bad" 2>/dev/null
      fi
    done
    if [ $_bad = 0 ]; then
      $BB cp "$_d/done" "$_t/done" 2>/dev/null && rm -f "$_d/done"
      echo "$_d" | $BB grep -qE '^/data/nemesis/drivelog/sessions/[0-9]{4}-[0-9]{6}$' && rmdir "$_d" 2>/dev/null
    else
      blog "drivelog: old session ${_d##*/}: $_bad file(s) did not verify on the SSD, kept on the head unit"
    fi
  done
  # 헤드유닛 안 상세 기록(drivelog_internal=1로 SSD 없을 때 쓴 것): 지금 쓰는 세션이 아닌 것만, 파일마다 md5 확인 후 지움
  for _d in $INT/*; do
    [ -d "$_d" ] || continue
    echo "$_d" | $BB grep -qE '^/data/nemesis/dn8/dlint/[0-9]{8}-[0-9]{6}-[0-9a-f]{8}$' || continue
    [ "$_d" = "$SES" ] && continue
    _t="$_M/internal/${_d##*/}"; mkdir -p "$_t" 2>/dev/null || continue
    _bad=0
    for _f in "$_d"/*; do
      [ -f "$_f" ] || continue
      $BB cp "$_f" "$_t/${_f##*/}" 2>/dev/null; sync
      if [ "$($BB md5sum "$_f" 2>/dev/null | $BB cut -c1-32)" = "$($BB md5sum "$_t/${_f##*/}" 2>/dev/null | $BB cut -c1-32)" ]; then rm -f "$_f"; _n=$((_n + 1))
      else _bad=$((_bad + 1)); mv "$_t/${_f##*/}" "$_t/${_f##*/}.md5bad" 2>/dev/null; fi
    done
    [ $_bad = 0 ] && rmdir "$_d" 2>/dev/null
  done
  [ $_n -gt 0 ] && { blog "drivelog: moved $_n item(s) from the head unit to $_M (md5 checked)"; sync; }
}
dl_cfg() {
  DRIVELOG=1; DL_TAGS="ExSL ClusterService SystemService CoNA dn8bridge"; DL_MB=1008; DL_INT=0; DL_INT_MB=256
  [ -f $C/config ] || return 0
  while IFS='=' read _k _v; do
    _v=${_v%%#*}; _v=$(echo $_v)
    case "$_k" in
      drivelog) [ -n "$_v" ] && DRIVELOG=$_v ;;
      drivelog_tags) [ -n "$_v" ] && DL_TAGS=$_v ;;
      drivelog_mb) [ -n "$_v" ] && DL_MB=$_v ;;
      drivelog_internal) [ -n "$_v" ] && DL_INT=$_v ;;
      drivelog_internal_mb) [ -n "$_v" ] && DL_INT_MB=$_v ;;
    esac
  done < $C/config
  # H1(12-02, 차에서 잼): 이 헤드유닛의 logcat은 -r 값을 무시하고 늘 약 1MB마다 돌린다(-r 4/16/32/4096 모두 1MB). -n은 지킨다.
  # 그래서 파일 하나 = 1MB로 보고 개수로 상한을 맞춘다(세션 약 DL_MB MB). -r 1024는 그 동작을 적어 두는 값일 뿐.
  DL_KB=1024; DL_N=$(( DL_MB - 1 )); [ $DL_N -lt 1 ] && DL_N=1
}

SES=; VOL=; MODE=; LSZ=; LGROW=0; RETRY=0; TOASTED=0; FULLTOAST=0; T=0
INT=/data/nemesis/dn8/dlint     # 헤드유닛 안 상세 기록 자리(drivelog_internal=1일 때만)
INT_MINFREE_MB=300
rm -f $DPID
while :; do
  cfg_load; dl_cfg
  if [ "$DRIVELOG" != 1 ]; then dl_alive && dl_stop "drivelog=0"; sleep 10; continue; fi
  # 기록할 곳: SSD(dn8log 표시가 있는 볼륨)가 먼저. 없으면 설정 drivelog_internal=1일 때만 헤드유닛 안(작은 상한).
  _v=$(dl_vol); _mode=ssd
  if [ -z "$_v" ]; then
    if [ "$DL_INT" = 1 ]; then _v=$INT; _mode=int; mkdir -p $INT 2>/dev/null
    else { dl_alive || [ -n "$SES" ]; } && dl_stop "volume gone or no dn8log"; sleep 10; continue; fi
  fi
  if [ -n "$SES" ] && { [ "$_v" != "$VOL" ] || [ "$_mode" != "$MODE" ]; }; then dl_stop "target changed ($MODE -> $_mode)"; fi
  if [ $_mode = ssd ] && dl_full $_v; then
    [ -n "$SES" ] && dl_stop "volume free space under 5%"
    [ "$(state_get drivelog)" = full ] || { state_set drivelog full; blog "drivelog: volume free space under 5% -> not recording (nothing deleted)"; }
    [ "$FULLTOAST" = 1 ] || { FULLTOAST=1; toast "SSD 여유 5% 미만 — 주행 기록 중지"; }   # J4: 부팅당 한 번
    sleep 60; continue
  fi
  if [ $_mode = int ] && dl_lowdata; then
    [ -n "$SES" ] && dl_stop "/data free under ${INT_MINFREE_MB}MB"
    [ "$(state_get drivelog)" = full-internal ] || { state_set drivelog full-internal; blog "drivelog: /data free under ${INT_MINFREE_MB}MB -> not recording internally"; }
    sleep 60; continue
  fi
  if ! dl_alive; then
    if [ -n "$SES" ]; then
      dl_stop "logcat ended"; state_set fault drivelog-stalled; RETRY=$(( $(up) + 60 ))
    fi
    [ $(up) -lt $RETRY ] && { sleep 10; continue; }
    VOL=$_v; MODE=$_mode; _b=$(bootid)
    if [ $MODE = ssd ]; then SES=$VOL/dn8log/$($BB date '+%Y%m%d-%H%M%S')-${_b%%-*}; _kb=$DL_KB; _nn=$DL_N
    else SES=$INT/$($BB date '+%Y%m%d-%H%M%S')-${_b%%-*}; _kb=$DL_KB; _nn=$(( DL_INT_MB - 1 )); [ $_nn -lt 1 ] && _nn=1; fi
    if ! mkdir -p $SES 2>/dev/null; then blog "drivelog: cannot create $SES"; SES=; RETRY=$(( $(up) + 60 )); sleep 10; continue; fi
    dl_info
    if [ "$DL_TAGS" = all ]; then
      logcat -v threadtime -f $SES/logcat.txt -r $_kb -n $_nn > /dev/null 2>&1 &
    else
      logcat -v threadtime -f $SES/logcat.txt -r $_kb -n $_nn -s $DL_TAGS > /dev/null 2>&1 &
    fi
    echo $! > $DPID
    LSZ=; LGROW=$(up); T=0
    state_set drivelog "on $SES"
    $BB grep -q '^fault=drivelog-stalled$' $C/state && state_set fault ""
    blog "drivelog: recording ($MODE) to $SES (tags: $DL_TAGS)"
    [ $TOASTED = 0 ] && [ $MODE = ssd ] && { TOASTED=1; toast "주행 기록 시작 → SSD"; }
    [ $MODE = ssd ] && dl_migrate
  fi
  # 기록 중: 늘어나는지(돌리기로 logcat.txt가 새로 시작하면 크기가 줄어드니 "바뀌었는지"로 본다)
  _s=$($BB wc -c < $SES/logcat.txt 2>/dev/null)
  if [ "$_s" != "$LSZ" ]; then LSZ=$_s; LGROW=$(up)
  elif [ $(( $(up) - LGROW )) -ge 60 ] && pidfile_alive $C/bl.pid logcat; then
    blog "drivelog: logcat.txt not growing for 60 s while the bridge logcat is alive"
    dl_stop "stalled"; state_set fault drivelog-stalled; RETRY=$(( $(up) + 60 )); sleep 10; continue
  fi
  T=$(( T + 10 ))
  [ $(( T % 30 )) = 0 ] && sync
  [ $(( T % 60 )) = 0 ] && [ $MODE = ssd ] && dl_copy
  [ $(( T % 300 )) = 0 ] && [ $MODE = ssd ] && dl_migrate
  sleep 10
done
