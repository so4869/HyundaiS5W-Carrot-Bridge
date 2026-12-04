#!/bin/bash
# 헤드유닛 내부의 끝난 주행 기록을 원격 셸로 가져와 drive_results/<기록>에 저장하고,
# 모든 파일의 md5가 같을 때만 헤드유닛에서 지운다. 지금 기록 중인 폴더(current)는 건드리지 않는다.
# 쓰기: pull_sessions.sh <받을 폴더>   (또는 DN8_DRIVE_RESULTS)
T=$(cd "$(dirname "$0")" && pwd); HU="$T/hu.py"; DST=${1:-$DN8_DRIVE_RESULTS}
[ -n "$DST" ] || { echo "usage: pull_sessions.sh <받을 폴더>"; exit 2; }
B=/system/bin/busybox; S=/data/nemesis/drivelog/sessions
cur=$($HU "cat /data/nemesis/drivelog/current" | tr -d '\r\n'); cur=${cur##*/}
echo "current (kept): $cur"
for s in $($HU "ls $S"); do
  s=$(echo $s | tr -d '\r')
  [ -z "$s" ] && continue
  # 지금 기록 중인 폴더는 건너뛴다(끝난 표시 done이 있으면 가져옴)
  [ "$s" = "$cur" ] && ! $HU "[ -f $S/$s/done ] && echo y" | grep -q y && continue
  mkdir -p "$DST/$s"
  ok=1; n=0
  while read sum f; do
    [ -z "$f" ] && continue
    f=${f##*/}
    $HU get "$S/$s/$f" "$DST/$s/$f" > /dev/null || { ok=0; break; }
    [ "$(md5 -q "$DST/$s/$f")" = "$sum" ] || { echo "  md5 mismatch $s/$f"; ok=0; break; }
    n=$((n+1))
  done < <($HU "cd $S/$s && $B md5sum *")
  if [ $ok = 1 ] && [ $n -gt 0 ]; then
    $HU "rm -rf $S/$s" && echo "pulled $s ($n files), removed on head unit"
  else
    echo "kept $s on head unit (copy incomplete)"
  fi
done
$HU "$B df /data | $B tail -1"
