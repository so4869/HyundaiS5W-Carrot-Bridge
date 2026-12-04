#!/system/bin/sh
# dn8 cpu_replay (2026-11-30): 저장된 주행 logcat을 차의 busybox awk로 v0.6.1에 통과시켜 CPU 시간을 잰다(주차 중에).
#   sh cpu_replay.sh <입력 logcat> <결과 폴더> [awk 파일]
# 조회 켬(tiles)과 끔(notiles) 두 번. 결과: <폴더>/cpu.txt 에 "mode ticks_user ticks_sys wall_s" (1 tick = 1/100초),
# 출력 out.<mode>와 md5. 입력 길이(초)는 첫·끝 줄 시각으로 PC에서 계산한다.
BB=/system/bin/busybox
IN=$1; O=$2; AWK=${3:-/data/local/tmp/dn8shadow/bridge_v061.awk}
TILES=${TILES:-/data/nemesis/dn8/tiles}
[ -f "$IN" ] && [ -n "$O" ] || { echo "usage: cpu_replay.sh <in> <outdir> [awk]"; exit 2; }
mkdir -p $O || exit 1
up() { read _u _r < /proc/uptime; echo $_u; }
: > $O/cpu.txt
for mode in tiles notiles; do
  F=1; [ $mode = notiles ] && F=0
  t0=$(up)
  /system/bin/sh -c "$BB awk -v FILL=$F -v TILES=$TILES -v STATFILE=$O/stat.$mode -f $AWK < $IN > $O/out.$mode; read s < /proc/\$\$/stat; echo \$s" > $O/selfstat.$mode
  t1=$(up)
  set -- $($BB cat $O/selfstat.$mode)
  echo "$mode ${16} ${17} $t0 $t1 md5 $($BB md5sum $O/out.$mode | $BB cut -c1-32)" >> $O/cpu.txt
done
$BB cat $O/cpu.txt
