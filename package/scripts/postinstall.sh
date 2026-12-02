#!/system/bin/sh
# 설정이 없을 때만 기본값을 쓴다(업데이트해도 사용자 설정 유지)
mkdir -p /data/nemesis/dn8
[ -f /data/nemesis/dn8/config ] || cat > /data/nemesis/dn8/config <<'EOC'
enabled=1          # 0이면 아무것도 안 함(드라이버도 안 올림)
remote=1           # 개발용 원격 셸. 0이면 안 엶
school_cap=40      # 어린이보호구역 안 속도 상한(0 = 끔)
unknown_limit=0    # 도로 제한속도를 모를 때 보낼 값(0이면 당근이 30으로 처리)
comma_ip=auto      # auto 또는 콤마 고정 주소
debug=0            # 1이면 브리지 상태 변화를 /data/nemesis/dn8/bridge_dbg.txt에
EOC
F=/data/nemesis/dn8/config
grep -q '^fill=' $F || echo 'fill=1             # 1이면 내비가 제한속도를 모를 때 공공데이터 값으로 채움(0 = 끔)' >> $F
grep -q '^tiles=' $F || echo 'tiles=/data/nemesis/dn8/tiles   # 공공데이터 칸 파일 폴더(허브·USB 메모리로 옮기면 그 경로). 없거나 못 읽으면 모름(0)' >> $F
grep -q '^fill_max=' $F || echo 'fill_max=60        # 채우는 값의 상한(넘으면 안 씀). 0 = 상한 없음' >> $F
grep -q '^drivelog=' $F || echo 'drivelog=1         # 1이면 맨 위에 dn8log 폴더가 있는 USB 저장장치에만 상세 주행 기록(개발용). 0 = 끔' >> $F
grep -q '^drivelog_internal=' $F || echo 'drivelog_internal=0  # 1이면 SSD가 없을 때 헤드유닛 안(/data/nemesis/dn8/dlint, 256MB 돌려 쓰기)에 상세 기록, SSD가 꽂히면 옮김' >> $F
grep -q '^hub=' $F || echo 'hub=1              # 1이면 부팅마다 커널의 허브 거부를 메모리에서 풀어 허브를 쓸 수 있게 함(0 = 끔, 동글은 헤드유닛에 바로)' >> $F
grep -q '^conflict=' $F || echo 'conflict=chain     # 같은 방향에 제한이 다른 링크가 겹칠 때: chain(끝점 후보 빼기, 차로 수는 유지·낮출 때만, 못 정하면 가장 낮은 후보로 내림) / legacy(모름)' >> $F
# 0.2.7~0.2.8의 comma_kick(TCP 7712용)은 UDP로 옮기며 없어짐: 설정 줄도 지운다
sed -i '/^comma_kick=/d' $F 2>/dev/null || /system/bin/busybox sed -i '/^comma_kick=/d' $F
chmod 755 /data/nemesis/apps/dn8.bridge/svc/*.sh /data/nemesis/apps/dn8.bridge/bin/*.sh /data/nemesis/apps/dn8.bridge/bin/udpsend 2>/dev/null
# 0.2.x 때 시험으로 돌린 v0.6.1 그림자 실행은 0.3.0과 함께 끝낸다(E4): 프로세스와 파일(/data/local/tmp/dn8shadow) 정리
if [ -f /data/local/tmp/dn8shadow/pid ]; then kill $(cat /data/local/tmp/dn8shadow/pid) 2>/dev/null; fi
for _p in $(/system/bin/busybox grep -s -l "dn8[s]hadow" /proc/[0-9]*/cmdline 2>/dev/null | /system/bin/busybox cut -d/ -f3); do kill $_p 2>/dev/null; done
rm -rf /data/local/tmp/dn8shadow
# A2(12-02): 업데이트 때 옛 브리지 파이프(옛 awk·옛 설정)를 여기서 끝낸다. 0.3.1 첫 주행은 새 서비스가 살아 있는 옛 파이프를
# 물려받아 주행 내내 옛 것으로 돌았다. 이번 부팅의 pid 파일(logcat·udpsend)과, 명령줄에 브리지 표시(MARK=dn8mark)가 있는 awk.
# 새 브리지 서비스가 파이프가 없는 것을 보고 새 프로그램·새 설정으로 다시 띄운다(pipe.sig가 그 뒤를 지킴).
_bid=$(/system/bin/busybox cat /proc/sys/kernel/random/boot_id 2>/dev/null)
for _f in bl.pid pipe.pid; do
  [ -f /data/nemesis/dn8/$_f ] || continue
  set -- $(/system/bin/busybox cat /data/nemesis/dn8/$_f); [ "$2" = "$_bid" ] && kill $1 2>/dev/null
done
for _p in $(/system/bin/busybox grep -s -l "MARK=[d]n8mark" /proc/[0-9]*/cmdline 2>/dev/null | /system/bin/busybox cut -d/ -f3); do kill $_p 2>/dev/null; done
rm -f /dev/.dn8-updating /data/nemesis/dn8.updating
exit 0
