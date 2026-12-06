#!/system/bin/sh
# dn8.bridge / drivelog 서비스 (0.3.3, 개발용 상세 주행 기록, 12-01 제안, 설계 G1~G10, 기록기 B1~B6 12-02).
# 허브 뒤 SSD(USB 저장장치)에 상세 logcat을 바로 기록한다. 저장장치가 없거나 표시 폴더가 없으면 아무것도 기록하지 않는다.
#   G1 동의 표시: 마운트된 볼륨의 맨 위에 dn8log 폴더가 이미 있을 때만 쓴다(음악·설치용 USB에는 절대 안 씀).
#   G2 브리지와 완전히 따로: 파이프를 같이 쓰지 않는다. 이 서비스가 멈추거나 죽어도 브리지는 모른다.
#   G3 기록(0.3.2, B1~B3): 이 헤드유닛의 logcat -f는 1MB 파일 10개까지만 남기고 -s 꼬리표 거르기도 안 한다(12-02 실차:
#      주행 중 1분에 3MB, 마지막 약 3분 반만 남음). 그래서 -f를 버리고 묶음(chunk)마다 logcat 하나를 표준출력으로 파일에 쓴다:
#      logcat -v threadtime -s <꼬리표> dn8log > <세션>/logcat-<NNNN>.txt (꼬리표 all이면 -s 없이). 이 방식에서는 거르기가 된다
#      (브리지가 매일 쓰는 방식). drivelog_chunk_s(기본 600초)마다 다음 묶음으로: ① log -t dn8log "chunk <NNNN> end"
#      ② 새 logcat 시작 ③ 새 파일이 비지 않고 옛 파일에 그 끝 표시가 들어올 때까지(최대 10초) 기다림 ④ 옛 logcat 끝냄. 1초쯤 둘이 겹치는 것은 일부러다.
#      새 logcat은 링 버퍼부터 쏟으므로 바꾸는 사이에 빠지는 줄이 없다. 대신 겹친 줄이 있다(새 묶음 앞머리, 옛 묶음의 끝 표시 뒤).
#      PC에서 끝 표시를 양쪽의 자르는 자리로 쓴다: 묶음 N은 "chunk N-1 end" 다음 줄부터 "chunk N end" 줄까지(tools/dl_join.py).
#      차에서는 겹침을 지우지 않는다. awk 없음.
#      30초마다 log -t dn8log "alive <uptime>"(기록기 꼬리표에만 있음, 브리지는 안 봄): 차가 조용해도 파일이 늘어 G7 판정이 확실하다.
#   0.3.3(12-02): 위 묶음 바꾸기는 바꿀 때마다 새 logcat이 링 버퍼를 다시 쏟아 1분 동안 CPU 18%(코어 하나)를 썼다.
#      이제 세션 내내 logcat 하나만 돌리고 busybox split이 파일만 나눈다:
#      logcat -v threadtime -s <꼬리표> dn8log | busybox split -b <drivelog_chunk_mb>m -a 4 /proc/self/fd/0 <세션>/logcat-   (busybox 1.8.1 split은 "-"를 못 읽음)
#      → 파일 이름 logcat-aaaa, logcat-aaab, … 이름순으로 그냥 이어 붙이면 끝(겹침·끝 표시 없음, 줄이 파일 경계에서 잘릴 수 있음).
#      split은 읽은 만큼 바로 쓴다(버퍼를 쥐지 않음). SSD가 사라져 쓰기가 실패하면 split이 끝나고, logcat은 파이프가 닫혀 끝난다.
#      꼬리표 all이면 logcat -s '*:V' dn8log:V(명령줄에 dn8log가 있어야 우리 것으로 알아본다).
#      pid: /dev/.dn8-drivelog.pid = split, /dev/.dn8-drivelog.lc = logcat.
#   0.3.3 세션 이름: <6자리 일련번호>-<YYYYMMDD-HHMMSS>-<boot_id 8자>. 번호는 세션마다 1씩(SSD·내부 같이, $C/drivelog.seq).
#      부팅 직후 시계가 맞기 전(2015년)에 시작해도 정리·PC 정렬은 번호만 보므로 순서가 맞다.
#   G4 세션 폴더: dn8log/<번호>-<YYYYMMDD-HHMMSS>-<boot_id 앞 8자>/(0.3.3부터 번호). 같은 부팅에서도 다시 마운트되면 새 세션.
#   G5 60초마다(그리고 멈출 때) 브리지 기록·디버그·조회 통계·udpsend 상태·한 줄 정보를 세션 폴더로 복사(핫스팟 정보는 절대 안 넣음).
#      브리지 디버그 파일은 지금처럼 /data에 쓴다(SSD로 돌리지 않음: awk가 줄마다 닫으므로 USB가 멈추면 파이프가 멈춘다).
#   G6 기록 중 30초마다 sync.
#   G7 건강: logcat이 죽거나, 브리지 logcat은 살아 있는데 지금 묶음 파일이 60초 동안 안 늘면 멈추고 fault=drivelog-stalled, 60초 뒤 다시.
#   B6: SSD가 사라지거나 쓰기가 멈추거나 logcat이 끝나면, 그 일마다 한 번 커널 줄(usb|hub|scsi|sd?|FAT|reset|over-current|error)
#      마지막 60줄을 uptime과 함께 이 서비스 로그(/data)에 남긴다.
#   A3(12-02): 시작할 때 예전 기록기 logcat(업데이트·재시작 전 것)을 찾아 끝낸다(예전엔 pid 파일만 지워 고아가 남을 수 있었다).
#      빠지면(마운트 해제) 멈춤. r9(12-02): 기록을 시작할 때마다 어디에 쓰는지 알림("주행 기록 → SSD" / "주행 기록 → 헤드유닛 (SSD 없음)"),
#      SSD가 빠져 기록을 멈출 때(drivelog_internal=0)도 알림. SSD를 꽂고 뺄 때마다 바뀐 곳이 뜬다(예전엔 부팅당 한 번, SSD만).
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
#       drivelog_chunk_mb(0.3.3: 파일 하나 크기 MB, 기본 8, 1~64; drivelog_chunk_s는 안 씀), drivelog_mb는 0.3.2부터 안 씀(SSD는 5% 규칙만),
#       drivelog_internal=0|1(기본 0, 12-01 결정: SSD가 없을 때 헤드유닛 안에 상세 기록할지. 1이면 /data/nemesis/dn8/dlint/에
#       drivelog_internal_mb(기본 256MB) 상한으로 쓰고(B4: 넘으면 dlint 안의 우리 이름 묶음 파일만 오래된 것부터 지움),
#       /data 남은 공간 300MB 미만이면 멈춤. SSD가 꽂히면 SSD로 바꿔 쓰고 헤드유닛 안 기록은 파일마다 md5 확인 후 SSD로 옮긴다).
#   r9c(17번, 12-04): 저전압 감지 횟수. 고리마다(보통 10초, 기다리는 갈래는 60초) /proc/interrupts의 LOW_BAT_DET·ANT_POWER_ERR
#      두 줄의 횟수(CPU 합)를 셸 안에서 읽고(새 프로세스 없음), 지난 값과 다를 때만 이 서비스 로그와 기록기 꼬리표 dn8log로 한 줄.
#      서비스가 시작할 때 0이 아니면 그것도 한 줄(uptime 포함). 알림 없음. 줄을 못 읽으면 조용히 넘어간다.
#   r9e(12-04): 외부 저장장치(MODE ssd)에 기록하거나 설정 debug=1이면 꼬리표를 가리지 않고 전부 기록한다(all).
#      헤드유닛 안(MODE int)이고 debug가 1이 아니면 지금처럼 drivelog_tags(기본 5개)만. drivelog_tags=all이면 어디서든 전부.
#      순정 내비가 브리지가 읽는 5개 밖의 꼬리표에 무엇을 내는지(보호구역 안 방지턱 등) 찾으려는 것. 세션마다 정하고,
#      기록 중에 debug가 바뀌어 정해지는 꼬리표가 달라지면 그 세션을 끝내고 새 세션으로 다시 시작한다.
. /data/nemesis/apps/dn8.bridge/lib/common.sh

DPID=/dev/.dn8-drivelog.pid     # /dev = 메모리(재부팅하면 비워짐). 0.3.3: split pid
DLC=/dev/.dn8-drivelog.lc       # 0.3.3: 기록기 logcat pid
SEQF=/data/nemesis/dn8/drivelog.seq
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
dl_ours() {   # 0 = pid $1이 우리 기록기(logcat 또는 split). 브리지의 logcat(꼬리표에 dn8log 없음)은 아님
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ -d /proc/$1 ] || return 1
  _oc=$($BB tr '\0' ' ' < /proc/$1/cmdline 2>/dev/null)
  case "$_oc" in
    logcat*dn8log*|*/logcat*dn8log*|logcat*dlint*|*/logcat*dlint*) return 0 ;;   # 0.3.3 기록기 logcat(-s … dn8log), 0.3.1 이전(-f <경로>)
    *busybox\ split\ *dn8log/*|*busybox\ split\ *dlint/*) return 0 ;;          # 0.3.3 split
    logcat*|*/logcat*) $BB readlink /proc/$1/fd/1 2>/dev/null | $BB grep -qE '/dn8log/|/dlint/' ;;   # 0.3.2(표준출력 → 묶음 파일)
    *) return 1 ;;
  esac
}
dl_alive() { [ -f $DPID ] && [ -f $DLC ] && dl_ours "$($BB cat $DPID)" && dl_ours "$($BB cat $DLC)"; }
dl_kcap() {   # B6: $1 = 무슨 일. 그 일마다 한 번 부른다
  blog "drivelog: kernel lines at uptime $(up) ($1):"
  dmesg 2>/dev/null | $BB grep -iE 'usb|hub|scsi|sd[a-z]|fat|reset|over-current|error|low_bat|undervolt|brown' | $BB tail -60 | while read -r _l; do echo "  k $_l"; done
}
# r9e(12-04): 전체 기록에서도 Wi-Fi 줄은 뺀다(핫스팟·AP 이름이 찍힐 수 있는 꼬리표를 :S로 끔). 5종 기록에는 원래 없다
DL_QUIET="wpa_supplicant:S hostapd:S WifiStateMachine:S WifiService:S WifiMonitor:S WifiConfigStore:S WifiSettings:S WifiHW:S WifiWatchdogStateMachine:S SoftapController:S Tethering:S ConnectivityService:S dhcpcd:S Netd:S SplitConnectivityManager:S"
dl_eff() {   # r9e: 모드 $1(ssd|int)에서 쓸 꼬리표 -> _EFF. 고리마다 부르므로 변수로 돌려준다(명령 치환의 subshell 없음)
  if [ "$DL_TAGS" = all ] || [ "$1" = ssd ] || [ "$DEBUG" = 1 ]; then _EFF=all; else _EFF=$DL_TAGS; fi
}
rec_start() {   # 0.3.3: 세션 내내 logcat 하나 | split. RP = split pid(→ $DPID), logcat pid → $DLC
  $BB rm -f $DLC
  if [ "$DL_EFF" = all ]; then
    ( logcat -v threadtime -s '*:V' dn8log:V $DL_QUIET 2>/dev/null & echo $! > $DLC; wait ) | $BB split -b ${DL_CHUNK_MB}m -a 4 /proc/self/fd/0 $SES/logcat- 2>/dev/null &
  else
    ( logcat -v threadtime -s $DL_EFF dn8log 2>/dev/null & echo $! > $DLC; wait ) | $BB split -b ${DL_CHUNK_MB}m -a 4 /proc/self/fd/0 $SES/logcat- 2>/dev/null &
  fi
  RP=$!; echo $RP > $DPID
  _w=0; while [ $_w -lt 5 ] && [ ! -s $DLC ]; do sleep 1; _w=$(( _w + 1 )); done
}
rec_cur() { $BB ls $SES/logcat-[a-z][a-z][a-z][a-z] 2>/dev/null | $BB tail -1; }   # split이 지금 쓰는 파일(이름순 마지막)
# 파일 크기(바이트)를 _Z에 둔다. 파일을 읽지 않고 inode의 값을 본다(stat, 안 되면 ls -l의 다섯째 칸). 못 얻으면 빈 값.
# 이 busybox의 wc -c는 파일을 끝까지 읽는다. 8MB 묶음에 한 번에 CPU 2.5초였고 10초마다 불러 core 하나의 10%를 썼다(12-06 주행 중).
csize() {
  _Z=$($BB stat -c %s "$1" 2>/dev/null)
  case "$_Z" in ''|*[!0-9]*) set -- $($BB ls -l "$1" 2>/dev/null); _Z=$5 ;; esac
  case "$_Z" in *[!0-9]*) _Z= ;; esac
}
# 0.3.3: 지울 순서 = 예전 이름 세션(번호 없음, 0.3.2) 먼저, 그다음 번호 세션을 번호순. glob은 이름순이고 번호는 6자리 0채움.
INT_OLDG='/data/nemesis/dn8/dlint/[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-*/logcat-*'
INT_NEWG='/data/nemesis/dn8/dlint/[0-9][0-9][0-9][0-9][0-9][0-9]-*/logcat-*'
INT_RE='^/data/nemesis/dn8/dlint/([0-9]{6}-)?[0-9]{8}-[0-9]{6}-[0-9a-f]{8}/logcat-([0-9]{4}\.txt|[a-z]{4})$'
dl_int_trim() {   # B4: 헤드유닛 안 묶음 파일 합이 DL_INT_MB를 넘으면 오래된 것부터(지금 쓰는 파일 빼고) 지운다. KB로 셈(32비트)
  _lim=$(( DL_INT_MB * 1024 )); _tot=0; _nd=0; _cur=$(rec_cur)
  for _f in $INT_OLDG $INT_NEWG; do [ -f "$_f" ] || continue; set -- $($BB du -k "$_f"); _tot=$(( _tot + $1 )); done
  for _f in $INT_OLDG $INT_NEWG; do
    [ $_tot -le $_lim ] && break
    [ -f "$_f" ] && [ "$_f" != "$_cur" ] || continue
    echo "$_f" | $BB grep -qE "$INT_RE" || continue
    set -- $($BB du -k "$_f"); rm -f "$_f" && { _tot=$(( _tot - $1 )); _nd=$(( _nd + 1 )); }
  done
  [ $_nd -gt 0 ] && blog "drivelog: internal over ${DL_INT_MB}MB -> removed $_nd oldest chunk file(s), now ${_tot}KB"
  return 0
}
dl_stop() {   # $1 = 까닭. logcat을 먼저 끝내면 split이 남은 것을 다 쓰고 스스로 끝난다
  if [ -f $DLC ]; then _p=$($BB cat $DLC); dl_ours "$_p" && kill $_p 2>/dev/null; rm -f $DLC; fi
  if [ -f $DPID ]; then _p=$($BB cat $DPID); sleep 1; dl_ours "$_p" && kill $_p 2>/dev/null; rm -f $DPID; fi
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
    echo "tags: $DL_EFF (+dn8log; drivelog_tags $DL_TAGS, debug $DEBUG)  file: ${DL_CHUNK_MB}MB (logcat | split, join = cat in name order)  mode: $MODE  seq: $SEQ"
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
    echo "$_d" | $BB grep -qE '^/data/nemesis/dn8/dlint/([0-9]{6}-)?[0-9]{8}-[0-9]{6}-[0-9a-f]{8}$' || continue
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
  DRIVELOG=1; DL_TAGS="ExSL ClusterService SystemService CoNA dn8bridge"; DL_CHUNK_MB=8; DL_INT=0; DL_INT_MB=256
  [ -f $C/config ] || return 0
  while IFS='=' read _k _v; do
    _v=${_v%%#*}; _v=$(echo $_v)
    case "$_k" in
      drivelog) [ -n "$_v" ] && DRIVELOG=$_v ;;
      drivelog_tags) [ -n "$_v" ] && DL_TAGS=$_v ;;
      drivelog_chunk_mb) [ -n "$_v" ] && DL_CHUNK_MB=$_v ;;
      drivelog_internal) [ -n "$_v" ] && DL_INT=$_v ;;
      drivelog_internal_mb) [ -n "$_v" ] && DL_INT_MB=$_v ;;
    esac
  done < $C/config
  case "$DL_CHUNK_MB" in ''|*[!0-9]*) DL_CHUNK_MB=8 ;; esac; [ $DL_CHUNK_MB -lt 1 ] && DL_CHUNK_MB=1; [ $DL_CHUNK_MB -gt 64 ] && DL_CHUNK_MB=64
  case "$DL_INT_MB" in ''|*[!0-9]*) DL_INT_MB=256 ;; esac
}

SES=; VOL=; MODE=; LSZ=; LGROW=0; RETRY=0; FULLTOAST=0; T=0; RP=; SEQ=; DL_EFF=
dl_seq() {   # 다음 세션 번호(6자리). 파일이 없거나 깨졌으면 1부터. 차의 sh는 32비트지만 세션 수라 넘칠 일 없음
  _s=$($BB cat $SEQF 2>/dev/null); case "$_s" in ''|*[!0-9]*) _s=0 ;; esac
  _s=$(( $($BB expr "$_s" + 0) + 1 )); [ $_s -gt 999999 ] && _s=1
  echo $_s > $SEQF; sync
  SEQ=$($BB printf %06d $_s)
}
INT=/data/nemesis/dn8/dlint     # 헤드유닛 안 상세 기록 자리(drivelog_internal=1일 때만)
INT_MINFREE_MB=300
IRQ_LAST=
irq_read() {   # IRQ_NOW = "<LOW_BAT_DET 횟수> <ANT_POWER_ERR 횟수>" (줄이 없으면 -). 셸 안에서만 읽음(새 프로세스 없음)
  _lb=-; _ap=-
  [ -r /proc/interrupts ] || { IRQ_NOW="- -"; return 0; }
  while read -r _qln; do
    case "$_qln" in *LOW_BAT_DET*|*ANT_POWER_ERR*) ;; *) continue ;; esac
    set -- $_qln; shift; _qs=0     # " 40:  2  0  0  0  GIC 40 LOW_BAT_DET_4_5V" → 숫자 칸(CPU마다)만 더함
    while [ $# -gt 0 ]; do case "$1" in ''|*[!0-9]*) break ;; esac; _qs=$(( _qs + $1 )); shift; done
    case "$_qln" in *LOW_BAT_DET*) _lb=$_qs ;; *) _ap=$_qs ;; esac
  done < /proc/interrupts
  IRQ_NOW="$_lb $_ap"
}
irq_note() { blog "power irq: $1"; /system/bin/log -t dn8log "power irq: $1" 2>/dev/null; }
irq_check() {   # 고리마다 한 번. 바뀔 때만 한 줄(그때만 date·log 두 프로세스)
  irq_read
  case "$IRQ_NOW" in *-*) return 0 ;; esac     # 못 읽음: 조용히 넘어감(지난 값 그대로)
  read _iu _ix < /proc/uptime; _iu=${_iu%%.*}
  if [ -z "$IRQ_LAST" ]; then                  # 이 서비스가 시작해서 처음 읽은 값
    IRQ_LAST=$IRQ_NOW
    [ "$IRQ_NOW" = "0 0" ] || irq_note "at service start (uptime $_iu): LOW_BAT_DET_4_5V ${IRQ_NOW% *} ANT_POWER_ERR ${IRQ_NOW#* }"
    return 0
  fi
  [ "$IRQ_NOW" = "$IRQ_LAST" ] && return 0
  irq_note "changed at uptime $_iu: LOW_BAT_DET_4_5V ${IRQ_LAST% *} -> ${IRQ_NOW% *}, ANT_POWER_ERR ${IRQ_LAST#* } -> ${IRQ_NOW#* }"
  IRQ_LAST=$IRQ_NOW
}
[ -n "$DL_LIB" ] && return 0    # 차 안 시험이 함수만 읽을 때
# A3: 예전 기록기(업데이트·재시작 전 이 서비스가 띄운 logcat·split)가 살아 있으면 끝낸다. 브리지 logcat은 dl_ours가 거른다.
for _p in $($BB grep -s -l -E "[l]ogcat|[s]plit" /proc/[0-9]*/cmdline 2>/dev/null | $BB cut -d/ -f3); do
  dl_ours $_p && kill $_p 2>/dev/null && blog "drivelog: stopped a previous recorder process pid $_p"
done
rm -f $DPID $DLC
irq_check     # r9c: 시작할 때 0이 아니면 한 줄
while :; do
  irq_check   # r9c: 바뀌었을 때만 한 줄(아래 어느 갈래로 가든 고리마다 한 번)
  cfg_load; dl_cfg
  if [ "$DRIVELOG" != 1 ]; then dl_alive && dl_stop "drivelog=0"; sleep 10; continue; fi
  # 기록할 곳: SSD(dn8log 표시가 있는 볼륨)가 먼저. 없으면 설정 drivelog_internal=1일 때만 헤드유닛 안(작은 상한).
  _v=$(dl_vol); _mode=ssd
  if [ -z "$_v" ]; then
    if [ "$DL_INT" = 1 ]; then _v=$INT; _mode=int; mkdir -p $INT 2>/dev/null
    else
      [ -n "$SES" ] && [ "$MODE" = ssd ] && dl_kcap "SSD volume gone"
      [ -n "$SES" ] && toast "주행 기록 중지 — SSD 없음"
      { dl_alive || [ -n "$SES" ]; } && dl_stop "volume gone or no dn8log"; sleep 10; continue
    fi
  fi
  if [ -n "$SES" ] && { [ "$_v" != "$VOL" ] || [ "$_mode" != "$MODE" ]; }; then
    [ "$MODE" = ssd ] && [ "$_mode" = int ] && dl_kcap "SSD volume gone"
    dl_stop "target changed ($MODE -> $_mode)"
  fi
  if [ -n "$SES" ]; then dl_eff $MODE; [ "$_EFF" != "$DL_EFF" ] && dl_stop "tags changed ($DL_EFF -> $_EFF)"; fi   # r9e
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
      dl_kcap "recorder logcat ended"
      dl_stop "logcat ended"; state_set fault drivelog-stalled; RETRY=$(( $(up) + 60 ))
    fi
    [ $(up) -lt $RETRY ] && { sleep 10; continue; }
    VOL=$_v; MODE=$_mode; _b=$(bootid); dl_seq
    if [ $MODE = ssd ]; then SES=$VOL/dn8log/$SEQ-$($BB date '+%Y%m%d-%H%M%S')-${_b%%-*}
    else SES=$INT/$SEQ-$($BB date '+%Y%m%d-%H%M%S')-${_b%%-*}; fi
    if ! mkdir -p $SES 2>/dev/null; then blog "drivelog: cannot create $SES"; SES=; RETRY=$(( $(up) + 60 )); sleep 10; continue; fi
    dl_eff $MODE; DL_EFF=$_EFF
    dl_info
    rec_start
    LSZ=; LGROW=$(up); T=0
    state_set drivelog "on $SES"
    $BB grep -q '^fault=drivelog-stalled$' $C/state && state_set fault ""
    blog "drivelog: recording ($MODE) to $SES (tags: $DL_EFF +dn8log, logcat | split ${DL_CHUNK_MB}MB files)"
    if [ $MODE = ssd ]; then toast "주행 기록 → SSD"; else toast "주행 기록 → 헤드유닛 (SSD 없음)"; fi   # r9: 시작할 때마다
    [ $MODE = ssd ] && dl_migrate
  fi
  # 기록 중: 지금 파일(split이 쓰는 마지막 파일)의 이름이나 크기가 바뀌는지
  _cf=$(rec_cur); csize "$_cf"; _s="${_cf##*/} $_Z"
  if [ "$_s" != "$LSZ" ]; then LSZ=$_s; LGROW=$(up)
  elif [ $(( $(up) - LGROW )) -ge 60 ] && pidfile_alive $C/bl.pid logcat; then
    blog "drivelog: ${_cf##*/} not growing for 60 s while the bridge logcat is alive"
    dl_kcap "chunk not growing"
    dl_stop "stalled"; state_set fault drivelog-stalled; RETRY=$(( $(up) + 60 )); sleep 10; continue
  fi
  T=$(( T + 10 ))
  [ $(( T % 30 )) = 0 ] && { sync; /system/bin/log -t dn8log "alive $(up)"; }
  [ $(( T % 60 )) = 0 ] && [ $MODE = int ] && dl_int_trim     # B4: 헤드유닛 안이면 1분마다 예산 맞추기
  [ $(( T % 60 )) = 0 ] && [ $MODE = ssd ] && dl_copy
  [ $(( T % 300 )) = 0 ] && [ $MODE = ssd ] && dl_migrate
  sleep 10
done
