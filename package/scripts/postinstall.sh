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
grep -q '^fill_max=' $F || echo 'fill_max=60        # 채우는 값의 상한(넘으면 안 씀). 0 = 상한 없음' >> $F
grep -q '^hub=' $F || echo 'hub=1              # 1이면 부팅마다 커널의 허브 거부를 메모리에서 풀어 허브를 쓸 수 있게 함(0 = 끔, 동글은 헤드유닛에 바로)' >> $F
grep -q '^comma_kick=' $F || echo 'comma_kick=1       # 1이면 당근에 붙기 전에 콤마가 붙들고 있는 이 헤드유닛의 옛 7712 연결을 끊음(Carrot Web 터미널)' >> $F
chmod 755 /data/nemesis/apps/dn8.bridge/svc/*.sh /data/nemesis/apps/dn8.bridge/bin/*.sh /data/nemesis/apps/dn8.bridge/bin/commakick 2>/dev/null
rm -f /dev/.dn8-updating /data/nemesis/dn8.updating
exit 0
