# dn8-bridge v0.6.6r6 (2026-12-04): 순정 내비 logcat 줄 -> 당근(carrotpilot) TCP 7712용 JSON 한 줄.
#   v0.6: 도로 제한속도 조회(limit.awk v1)를 이 스크립트 안으로 합침. logcat 1개 -> awk 1개 -> nc 1개.
#   v0.6.1: CPU 줄이기 2건(쓰지 않는 CoNA 줄을 맨 앞에서 버림, 링크 단위 범위 검사) + 도로 제한속도가 바뀔 때 RL_BURST번 보냄.
#   v0.6.2: UDP 7706용 출력(WRAP=0) + 묶은 칸 파일(TLEVELS) 읽기.
#   v0.6.3: 내비의 현재 차로 수 읽기 + 겹친 후보를 좁히는 규칙(CONFLICT, 기본은 꺼짐) + 겹침 기록(DEBUG).
#   v0.6.4: 차로 수 규칙은 값을 유지하거나 낮출 때만 + 겹친 채로 값을 버려야 할 때 가장 낮은 후보 값으로 내림.
#   v0.6.5: 주 항목을 당근 목표가 가장 낮은 후보로 고름(방지턱이 카메라·보호구역에 밀리던 것), 보호구역에 덮인 방지턱 기억,
#           보호구역 상한을 알려진 제한(구역 카메라 -> 순정 지도)으로, 구역 안 제한 0 카메라가 상한을 지우던 것 고침.
#           r3: 기억 시간 40초·정지 중 안 셈, 40 넘는 구역 카메라는 15 m 안에서 찍혀야, 순정 지도 상한 끔(ZONE_MAP),
#               거리 0 카메라는 후보에서 뺌, 기억 거리를 마지막 방지턱 줄 시각부터 줄임.
#   v0.6.6: 보호구역 안 방지턱을 순정 앞길 목록(ClusterService ADASIS 줄)으로 찾음(순정 칸은 구역에 묶여 방지턱을 못 알림).
#           r2: 순정 방지턱이 15 m 안에서 다른 항목(구역 등)으로 바뀔 때도 목록의 같은 방지턱을 지움, 달리는데 위치가 안 가면 목록 버림.
#           r3: 새 경로 뒤 위치 줄이 없으면 HZ_GAP초 뒤 버림. r4: BMEM_SCALE 설명 고침(값 0.95는 그대로).
#           r6: 거리 0 위치 줄을 차속으로 채우던 것(r3~r5)을 뺌: 그 동안 순정 위치도 안 나아갔음(아래 HZ).
#
# 쓰는 법(차):  M=dn8mark-$$; log -t dn8bridge $M
#               logcat -v threadtime -s ExSL ClusterService SystemService CoNA dn8bridge \
#                 | busybox awk -v MARK=$M -v TILES=<칸폴더> -f bridge.awk | busybox nc <콤마IP> 7712
# 시험(PC):     awk -v DEBUG=1 -v DBGFILE=/dev/stderr -v TILES=tiles -f bridge.awk < 기록.log
#
# 범위(1단계): 가까운 거리 값만 쓴다. 거리 추적 없음.
#   - ExSL [GUIDE] updateAlertMainSafeInfo   : 방지턱(safeType 1) 남은 거리, 보호구역 안 상태(safeType 13)
#   - ExSL [GUIDE] updateAlertMainCameraInfo : 카메라·구간단속 종류, 제한속도, 남은 거리
#   - ClusterService updateSLIFNaviInformation: 도로 제한속도(mapSource 1), 도로 종류(linkClass)
#   - SystemService Vehicle Speed Changed    : 차속(정차 판단용)
#   - CoNA [ENGINE][POS_15]                  : 내비의 지도 매칭 위치 -> 공공데이터 칸 파일에서 도로 제한속도 조회(아래 FILL)
#   2km 앞 예고(PROLONG), 회전 안내, GreenZone은 이 판에서 읽지 않는다.
#
# 받는 쪽(둘 다 같은 carrot_serv.update()로 들어간다):
#   - UDP 7706(WRAP=0): carrot_man.py carrot_man_thread -> 줄 하나 = 데이터그램 하나 = {...} 그대로 update()에.
#     연결이 없어서, TCP에서 생기던 "죽은 옛 연결이 새 연결을 막는" 멈춤이 없다. 송신 프로그램이 한 줄을 한 데이터그램으로 보낸다.
#   - TCP 7712(WRAP=1): carrot_man.py carrot_navi_tcp_server -> {"rgdata":{...}} -> update(). 한 번에 한 연결만 받는다.
#   - "nRoadLimitSpeed" 키가 있어야 단속·회전 칸을 읽는다. 0을 보내면 당근이 30으로 바꾼다.
#   - 패킷마다 모든 칸을 다시 보낸다(빠진 칸은 당근이 기본값으로 지움).
#   - 약 8초 동안 패킷이 없으면 당근이 외부 내비 연결이 끊긴 것으로 본다 -> HB초마다 한 줄 보낸다.
#
# 설정(-v 로 바꿈):
#   SCHOOL_CAP   보호구역 안 속도 상한 km/h (0 = 끔)                         기본 40
#   SCHOOL_HOLD  상한을 걸 때 보내는 남은 거리 m(매 패킷 다시 채움)            기본 150
#   ZONE_MAX     보호구역 상한으로 쓸 알려진 제한의 최댓값. 넘으면 모르는 것으로 보고 SCHOOL_CAP   기본 50
#                상한 값 순서: 이 구역에서 본 카메라 제한(가장 낮은 것, 구역 끝까지 기억) -> (ZONE_MAP=1이면) 순정 지도 제한
#                (updateSLIF mapSource 1) -> SCHOOL_CAP. 조회 채움 값(FILL)은 쓰지 않는다.
#                카메라 제한이 SCHOOL_CAP 이하이면 본 즉시(구역에 들어설 때 앞에 떠 있던 것 포함), SCHOOL_CAP보다 높으면
#                구역 안에서 그 카메라가 15 m 안으로 찍혔을 때만 쓴다(멀리서 떴다 취소된 높은 값으로 상한을 올리지 않게).
#   ZONE_MAP     1이면 순정 지도 제한을 구역 상한으로 쓴다. 지금까지 기록의 구역 17곳 모두 0이라 맞는지 확인할 길이 없어 끔  기본 0
#   ZONE_CAM     1이면 구역 안에 카메라가 떠 있어도 구역 상한을 후보로 같이 비교(낮은 쪽을 보냄).
#                0이면 지금처럼 제한 있는 카메라가 떠 있는 동안은 카메라만.                          기본 0
#   주 항목 고르기: 당근(carrot_serv.py _update_sdi)은 카메라·구간단속이 주 항목이면 방지턱(nSdiPlusType 22)을 보지 않는다.
#     그래서 후보마다 당근이 낼 목표 속도를 같은 식(calculate_current_speed)으로 계산해 가장 낮은 것을 주 항목으로 보낸다.
#     카메라 = 곡선(거리, 제한 x CR_SF%, CR_END초), 구간단속 중(cameraType 1)·보호구역 = 제한 x CR_SF% 평평,
#     방지턱 = 곡선(거리, BUMP_SPEED, BUMP_TIME초). 방지턱은 다른 주 항목보다 BUMP_MARGIN 이상 낮을 때만 올리고
#     (일찍 올리면 상한보다 높은 목표가 나감). 올린 뒤에도 매 패킷 다시 비교해 다른 후보가 더 낮아지면 곧바로 넘긴다
#     (r2: 뒤에 뜬 카메라). 올린 동안은 주 항목을 비우고
#     nSdiPlusType 22만 보낸다(카메라·보호구역이 없을 때 보내던 것과 같은 모양). 도로 종류 1(고속)에서는 당근이 방지턱을 안 본다.
#   CR_SF(105) CR_DECEL(120, x0.01 m/s^2) CR_END(7) BUMP_SPEED(20) BUMP_TIME(1) BUMP_END(2 m): 당근 설정과 같게 둔다
#     (AutoNaviSpeedSafetyFactor, AutoNaviSpeedDecelRate, AutoNaviSpeedCtrlEnd, AutoNaviSpeedBumpSpeed, AutoNaviSpeedBumpTime,
#      AutoNaviSpeedBumpEndDistance/100). 콤마에서 읽어 오지 않는다. PC의 점검 도구가 다르면 알려 준다.
#   BUMP_MARGIN  방지턱을 주 항목으로 올리는 차이(km/h)                                            기본 3
#   BMEM_MAX(150 m) BMEM_SEC(40) BMEM_SCALE(0.95): 순정이 방지턱(safeType 1)을 보호구역(13)으로 곧바로 덮었을 때,
#     마지막 거리가 BMEM_MAX 이하이고 차속을 알면 기억한다. 남은 거리는 마지막 방지턱 줄 시각(1초 안이면)부터
#     차속 x 시간 x BMEM_SCALE로 줄인다. 로그 차속으로 셈한 거리는 순정 위치 거리보다 약 4.6% 짧고(실측 1.046),
#     0.95는 그 위에 더 늦게 풀리게 하는 여유다.
#     BMEM_SEC초(정지 중에는 안 셈: 마지막 정지 뒤부터)가 지나거나, "항목 없음"이 오거나,
#     새 방지턱이 오거나, 추정 거리가 0 이하이면 버린다.
#   HZ           1이면 보호구역 안에서 앞길 목록(ClusterService NaviCluster.updateSTD_* 줄, ADASIS v2)의 방지턱을 쓴다  기본 1
#                순서: 순정 방지턱 알림(safeType 1) -> 없으면 (구역 안) 앞길 목록과 기억한 방지턱(BMEM) 중 가까운 쪽.
#                단 기억 거리가 BUMP_END 이하로 내려가면 목록 쪽을 쓴다(같은 방지턱에서 풀렸다 다시 걸리지 않게).
#                순정 방지턱 알림이 "지남"(15 m 안에서 끝남)이면 목록의 앞 HZ_DUP m 안 방지턱도 지운다(목록이 순정보다
#                조금 길어서, 순정이 지났다고 한 방지턱을 목록이 몇 m 더 들고 있다가 다시 거는 것을 막음).
#                순정 방지턱 알림이 15 m 안에서 다른 항목(보호구역 13 등)으로 바뀔 때도 같이 지운다(남은 거리는 기억이 맡음).
#                POS offset = 직전 POS 뒤로 간 거리 m, PROLONG(value 6 = 과속방지턱) offset = 보낸 순간 차에서 방지턱까지 m.
#                SEG offset 0(retransmission 0) = 새 경로: 목록을 비우고 다시 받는다. 시작을 못 본 경로는 쓰지 않는다.
#                POS·PROLONG의 cyclicCounter가 +1이 아니거나(같은 값 반복 포함) POS가 HZ_GAP초 끊기면 목록을 버린다
#                (다음 새 경로까지 없음). PROLONG은 profiletype 16·value 6만 방지턱으로 받는다.
#                차속 > 10 km/h인데 offset 0인 위치 줄만 HZ_GAP초 넘게 이어져도 버린다(거리가 안 가는 위치 줄은 없는 것과 같음).
#                그보다 짧은 0은 그대로(간 거리 0) 두고 차속으로 채우지 않는다. 기록(12-04): 새 경로 직전이 아닌 거리 0 줄
#                8줄에서 그 앞뒤 순정 알림의 남은 거리 감소 / 차속 거리가 0 다섯, 0.11~0.33 셋(보통 위치 줄 구간은 가운데
#                1.03). 뒷줄이 있는 10묶음 중 6개는 앞줄이 차속보다 4.5~10.8 m 더 간 뒤의 0이었다. 곧 거리 0은 대개 앞줄
#                넘침의 되갚음이고 순정 위치도 안 나아간 것이라, 채우면 목록이 순정보다 앞선다(일찍 놓음).
#                차속 10 이하의 0은 위 HZ_GAP초 셈에 넣지 않는다(반올림으로 정상일 수 있음).
#                새 경로 뒤 HZ_GAP초 안에 위치 줄이 없어도 버린다.
#                달리는 중 새 경로가 오면 앞 목록을 비운다(기록 17번, 앞 방지턱 40개 중 38개는 새 경로에 다시 안 왔고
#                그 자리에서 순정도 방지턱을 알리지 않았다: 길이 바뀐 것). 그때 "horizon: new path (dropped N)".
#   HZ_GAP(3.5 s) HZ_DUP(15 m: 이 안의 두 방지턱은 하나로) HZ_KEEP(30 m: 지난 뒤 이만큼 가면 지움)
#   HZ_PAST      목록 거리가 BUMP_END+1 m 이하가 되면 BUMP_END+1로 고정해 보내고(방지턱 속도 유지), 목록상 지나서
#                이만큼(m) 더 가면 놓는다. 다가갈 때는 목록 거리 그대로. 목록이 순정보다 이미 조금 길어서
#                (마지막 행 p50 +3 m) 0이어도 방지턱 뒤에 놓는다(12-04 결정)                                   기본 0
#   UNKNOWN_LIMIT 도로 제한속도를 모를 때 보낼 값(0이면 당근이 30으로 처리)    기본 0
#   HB           보내는 최소 주기(초)                                         기본 1
#   RL_BURST     도로 제한속도 값이 바뀐 패킷을 이 횟수만큼 이어서 보냄(1 = 한 번만)        기본 6
#                당근은 지금 값과 다른 도로 제한속도가 6패킷 이어져야 받아들인다(carrot_serv.py 1717~1725행,
#                시간이 아니라 패킷 수로 셈). 1초에 한 번 보내면 약 6초 늦는다(2026-11-30 주행에서 5.5~7.5초).
#                값의 안정은 이쪽에서 이미 확인하므로(조회 채택 규칙) 바뀐 패킷을 6번 보내 바로 받아들이게 한다.
#   STALE        달리는 중 이 초 동안 갱신이 없으면 그 항목을 내림             기본 4
#   ZONE_OFF     보호구역 "항목 없음"이 이 초 이어지면 구역을 벗어난 것으로 봄   기본 1
#   FILL         1이면 내비가 도로 제한속도를 모를 때 조회 값으로 채움(0 = 조회 자체를 안 함)   기본 1
#   FILL_MAX     조회 값이 이보다 크면 쓰지 않음(아래 설명)                                  기본 60
#   TILES        칸 파일 폴더(<TILES>/<int(경도*100)>/<int(위도*100)>.t). 비우면 조회 안 함    기본 없음
#   TLEVELS      찾아볼 칸 크기(0.01도의 몇 배인지)를 큰 것부터. 묶은 칸은 <TILES>/<배수>/<x>/<y>.t      기본 "4 2 1"
#                x = int(int(경도*100)/배수), y도 같음. 파일 안 좌표는 그 파일의 원점 기준. 묶은 칸이 없는 폴더에서는
#                1배짜리(지금 배치)만 읽힌다. 내용이 적은 곳만 묶어 파일 수를 줄이려는 것(전국 6.4만 개 -> 약 1만 개).
#   WRAP         1이면 {"rgdata":{...}}(TCP 7712용), 0이면 {...}만(UDP 7706용)                        기본 1
#   CONFLICT     같은 방향 RADIUS 안에 제한속도가 다른 링크가 겹칠 때의 처리                           기본 legacy
#                legacy = 모름(v0.6.2까지와 같음). chain = 아래 순서로 후보를 좁혀, 남은 후보의 제한이 하나면 그 값:
#                  1) 차가 링크 중간에 걸린 후보가 있으면 그것만 남긴다(가장 가까운 점이 링크 끝점인 후보는 뺀다.
#                     정지선에 서 있으면 아직 앞 링크 위이고, 다음 링크는 시작점만 가깝다)
#                  2) 내비의 현재 차로 수(CoNA [ENGINE][POS]의 Lane, 3초 안의 값)와 차로 수가 같은 후보가 있으면 그것만 남긴다.
#                     단, 그렇게 나온 값이 지금 쓰는 값보다 높으면(또는 쓰는 값이 없으면) 받아들이지 않는다.
#                     내비의 차로 수가 실제와 다른 구간이 있어서, 이 규칙만으로 값을 올리면 틀리게 높은 값이 나왔다
#                     (주행 11개 채점: 222초 중 12초). 올리는 것은 겹침 없는 보통 매칭에 맡긴다.
#                  3) 그래도 값이 여럿이면 모름. 다만 그 상태가 이어져 쓰던 값을 버려야 할 때(LK_LOST초),
#                     1)을 거치고 남은 후보 중 가장 낮은 제한이 쓰던 값 이하이면 0으로 버리는 대신 그 값으로 내린다.
#                     내린 값은 겹친 후보에 그 값이 남아 있는 동안 유지한다. 0은 당근에 30으로 들어가므로,
#                     이 규칙은 30을 "쓰던 값 이하의 후보 값"으로 바꿀 뿐 쓰던 값보다 높아지는 일은 없다.
#                칸 파일 둘째 칸은 "겹침 표시 + 10 x 차로 수"로 읽는다(예: 30 = 3차로, 21 = 2차로·겹침 표시).
#                차로 수가 없는 옛 칸 파일(0/1)에서는 2)가 걸리지 않는다.
#                DEBUG=1이면 어느 설정에서든 겹칠 때마다 한 줄 적는다(좌표 없음):
#                  "lk cf nl=<내비 차로|0> chain=<값>/<interior|lanes|lanescap|none> c=<제한>/<거리 dm>/<차로>/<끝점 0|1>,..."
#                  (lanescap = 차로 수로는 좁혀졌지만 값이 높아지는 쪽이라 받아들이지 않음)
#   STATFILE     있으면 1분마다 덮어씀: "run <MARK> secs <s> moving <s> filled <s> over60 <s> max <값>"
#   LK_HOLD(3) LK_LOST(5) LK_STALE(3) MINSPD(1.5) RADIUS(20) HDGTOL(45) OVERLAP(limit|strict): 조회 규칙(아래)
#   MARK         이 문자열이 든 줄이 나올 때까지는 상태만 따라가고 보내지 않음(아래 설명)      기본 없음
#   DEBUG        1이면 상태 변화를 DBGFILE에 덧붙여 적음(DBGFILE을 안 주면 적지 않음)
#   DBGFILE      디버그 줄을 적을 파일. 기본값 없음(차에는 /dev/stderr가 없다)
#
# MARK: logcat은 시작할 때 버퍼에 남은 지난 줄부터 내보낸다. 그대로 두면 몇십 초 전의 카메라·방지턱이
#   잠깐 다시 전송된다. 시작 직전에 `log -t dn8bridge <표시>`로 로그에 표시를 남기고 그 문자열을 MARK로 주면,
#   표시 줄을 만나기 전까지는 상태만 갱신하고 전송하지 않는다(시계에 의존하지 않음).
#
# FILL: 순정 내비는 시내 도로 대부분에서 제한속도를 주지 않는다(0). 내비의 지도 매칭 위치로 공공데이터(표준노드링크)
#   칸 파일에서 제한속도를 찾아, 내비 값이 0일 때만 그 값을 쓴다. 내비가 준 값은 바꾸지 않는다.
#   조회 값이 0(모름)이거나 FILL_MAX 초과이면 쓰지 않는다. 칸 파일이 없거나 읽지 못하면 모름이다(단속·방지턱 전송은 그대로).
#   매칭(위치 한 점마다): 진행 방향 차 HDGTOL도 이내이고 RADIUS m 이내인 링크 중 가장 가까운 것. 제한이 0이면 모름.
#     RADIUS 안에 같은 방향인데 제한이 다른 링크가 있으면 모름(고가·지하차도·측도를 잘못 고르는 것 방지).
#     OVERLAP=strict 이면 RADIUS 안에 겹친 구간 표시 링크가 하나라도 있으면 모름.
#   채택: 더 높은 값(모름에서 처음 포함)은 같은 값이 LK_HOLD초 이어져야, 더 낮은 값은 같은 값 두 표본이면 채택(틀려도 낮은 쪽이 안전).
#     맞는 링크가 LK_LOST초 없으면 버림. 위치가 LK_STALE초 넘게 안 오면 0. 속도가 MINSPD m/s 미만이면 직전 값 유지. 30~110의 10 단위만.
#   FILL_MAX: 내비가 제한속도를 모르는 곳은 내비 도로 등급 0(이면·일반 시내 도로)뿐이었고(주행 기록 교차표),
#   고속·도시고속·간선에서는 내비가 항상 값을 줬다. 그러니 내비가 모르는데 데이터가 70 이상을 주면
#   옆이나 위의 고속 도로 링크에 잘못 붙은 것일 가능성이 높다. 그런 값은 버린다.
#   v0.5까지는 조회를 다른 프로세스(limit.awk)가 하고 로그 줄(dn8limit)로 넘겼다. 합친 이유: logcat·프로세스 하나씩 줄이고
#   매초 log 명령 실행과 로그를 한 바퀴 도는 지연을 없앤다. 조회 계산은 limit.awk v1(sha256 a9677a41…)과 같다.
#
# busybox 1.8.1 awk에서 돌게 썼다: gensub·strftime·systime·배열 길이·정규식 반복 횟수 {n}·atan2(차에서 죽음)를 쓰지 않는다.
# 파일은 getline < 파일 로 읽고, 연 적 없는 파일은 close() 하지 않는다.
# 수 값 규칙(차의 awk 버그, 2026-12-01 실차): 배열 원소가 한 번이라도 글자로 쓰이면(이어 붙이기, 첨자, in 검사, %s 출력)
#   그 원소에서 복사해 return으로 내보낸 값이 글자로 비교된다. 그래서 배열에서 꺼낸 값을 return하거나 다른 함수에 넘길 때는
#   반드시 "+ 0"을 붙인다. 함수 안에서 바로 비교하는 것은 괜찮다.

function br(s, key,   i, r, j) {
  # "key[값]" 꼴. 못 찾으면 "".
  i = index(s, key "[")
  if (i == 0) return ""
  r = substr(s, i + length(key) + 1)
  j = index(r, "]")
  if (j == 0) return ""
  return substr(r, 1, j - 1)
}

function kv(s, key,   i, r) {
  # "key:값" 또는 "key: 값" 꼴의 수. 못 찾으면 -1.
  i = index(s, key ":")
  if (i == 0) return -1
  r = substr(s, i + length(key) + 1)
  sub(/^ +/, "", r)
  return r + 0
}

function tsec(t,   a, n) {
  # "HH:MM:SS.mmm" -> 초. 자정을 넘으면 하루를 더한다.
  n = split(t, a, ":")
  if (n != 3) return last_t
  n = a[1] * 3600 + a[2] * 60 + a[3] + day_off
  if (last_t > 0 && n < last_t - 43200) { day_off += 86400; n += 86400 }
  return n
}

function newer(a, b) { return a > b ? a : b }

function curve(d, v, t,   sv, dd, x) {
  # 당근 calculate_current_speed(66a728a 361행)와 같은 식. d = 남은 거리 m, v = 목표 km/h, t = 미리 맞출 초. km/h를 돌려준다.
  sv = v / 3.6; dd = d - sv * t
  if (dd <= 0) return v + 0
  x = sqrt(sv * sv + 2 * CR_DECEL / 100 * dd) * 3.6
  if (x > 250) x = 250
  return (x < v) ? v + 0 : x + 0
}

function zone_limit(   z, why) {
  z = SCHOOL_CAP; why = "default"
  if (zone_cam > 0) { z = zone_cam; why = "camera" }
  else if (ZONE_MAP && road_limit > 0 && road_limit <= ZONE_MAX) { z = road_limit; why = "map" }
  if (z != zone_lim_v) { dbg("school zone limit " z " (" why "; camera " zone_cam ", map " road_limit ")"); zone_lim_v = z }
  return z + 0
}

function zone_leave(why) {
  zone = 0; zone_none_t = 0; zone_cam = 0; zone_lim_v = -1
  dbg("school zone: left" why); mark()
}

function hz_drop(why) {
  if (hz_ok) { dbg("horizon: list dropped (" why ", " hz_n " bump(s))"); mark() }
  hz_ok = 0; hz_n = 0
}

function hz_pass(   i, r, n) {
  # 순정 방지턱 알림이 "지남"으로 끝남: 목록에서 앞 HZ_DUP m 안의 방지턱도 지난 것으로 지운다(같은 방지턱 되걸림 막기)
  n = 0
  for (i = 1; i <= hz_n; i++) {
    r = hz_b[i] - hz_odo
    if (r > -HZ_KEEP && r <= HZ_DUP) { hz_b[i] = hz_b[hz_n]; hz_n--; i--; n++ }
  }
  if (n) dbg("horizon: " n " bump(s) passed with navi")
}

function hz_ahead(   i, r, b) {
  # 목록에서 가장 가까운 앞 방지턱까지 남은 거리 m. 지났어도 HZ_PAST m 안이면 BUMP_END+1(방지턱 속도 유지).
  # 없으면 -1. 지난 지 HZ_KEEP m 넘은 것은 지운다.
  b = -1
  for (i = 1; i <= hz_n; i++) {
    r = hz_b[i] - hz_odo
    if (r < -HZ_KEEP) { hz_b[i] = hz_b[hz_n]; hz_n--; i--; continue }
    if (r <= BUMP_END + 1) { if (r <= -HZ_PAST) continue; r = BUMP_END + 1 }
    if (b < 0 || r < b) b = r
  }
  return b
}

function bmem_drop(why) {
  if (bmem_on) { dbg("bump memory dropped (" why ", " int(bmem_d) " m)"); mark() }
  bmem_on = 0; bmem_d = 0
}

function mark() { if (!dirty) dirty_t = now; dirty = 1 }

function dbg(m) {
  # 덧붙이기(>>)로 쓴다: ">"는 표준오류가 파일일 때 그 파일을 처음부터 덮어쓰는 awk가 있고,
  # 명령으로 넘기는 방식(print | "cmd")은 차의 busybox 1.8.1 awk에서 동작하지 않는다(2026-11-29 실차 확인).
  if (DEBUG) { print "# " $1 " " $2 " " m >> DBGFILE; close(DBGFILE) }
}

function cam_clear(why) {
  if (cam_on) dbg("camera off (" why ", last " cam_dist " m)")
  cam_on = 0; cam_ct = 0; cam_limit = 0; cam_dist = 0
}

function safe_clear(why) {
  if (safe_on) dbg("safe item off (" why ", type " safe_type ", last " safe_dist " m)")
  safe_on = 0; safe_type = 0; safe_dist = 0
}

# --- 도로 제한속도 조회(limit.awk v1에서 옮김) ---
function absf(x) { return x < 0 ? -x : x }
# 방위각(도, 0~360, 북=0 시계방향) = atan2(dx, dy). busybox 1.8.1 awk의 atan2()는 차에서 Segmentation fault로 죽어서(11-30)
# 다항식 아크탄젠트로 직접 계산한다(Abramowitz-Stegun 4.4.49, 오차 약 1e-5 rad).
function atanp(x,   z) { z = x * x; return x * (0.9998660 + z * (-0.3302995 + z * (0.1801410 + z * (-0.0851330 + z * 0.0208351)))) }
function bearing(dx, dy,   a) {
  if (dx == 0 && dy == 0) return 0
  if (absf(dx) <= absf(dy)) { a = atanp(dx / dy); if (dy < 0) a += (dx >= 0) ? 3.14159265 : -3.14159265 }
  else a = ((dx > 0) ? 1.57079633 : -1.57079633) - atanp(dy / dx)
  a = a * 180 / 3.14159265; if (a < 0) a += 360
  return a
}
function hdiff(a, b,   d) { d = absf(a - b); while (d >= 360) d -= 360; return d > 180 ? 360 - d : d }

# 칸 파일 읽기: 줄 = "제한 표시 x1 y1 x2 y2 ..."(칸 원점에서 1e-5도 단위)
function load_tile(ix, iy,   f, line, n, a, k, j, r, li, L, px, py) {
  # ix, iy는 0.01도 칸 번호. 큰 묶음부터 찾아 처음 열리는 파일을 쓴다(만드는 쪽이 한 곳에 파일 하나만 둔다).
  nl = 0; r = 0
  for (li = 1; li <= ntlev; li++) {
    L = tlevs[li]; px = int(ix / L); py = int(iy / L)
    f = (L == 1) ? TILES "/" px "/" py ".t" : TILES "/" L "/" px "/" py ".t"
    r = (getline line < f)
    if (r > 0) break
  }
  if (r <= 0) { tlev = 1; tix = ix; tiy = iy; dbg("lk tile " ix "/" iy " none"); return }
  tlev = L; tix = px; tiy = py
  while (r > 0) {
    n = split(line, a, " ")
    if (n >= 6) {
      nl++; lspd[nl] = a[1] + 0; lflag[nl] = (a[2] + 0) % 10; llan[nl] = int((a[2] + 0) / 10); lnp[nl] = int((n - 2) / 2)
      for (j = 1; j <= lnp[nl]; j++) {
        lx[nl, j] = a[1 + 2 * j] + 0; ly[nl, j] = a[2 + 2 * j] + 0
        # 링크 전체를 감싸는 범위(match_pt가 먼 링크를 통째로 건너뛰는 데 씀)
        if (j == 1) { bx0[nl] = lx[nl, 1]; bx1[nl] = lx[nl, 1]; by0[nl] = ly[nl, 1]; by1[nl] = ly[nl, 1] }
        else {
          if (lx[nl, j] < bx0[nl]) bx0[nl] = lx[nl, j]; if (lx[nl, j] > bx1[nl]) bx1[nl] = lx[nl, j]
          if (ly[nl, j] < by0[nl]) by0[nl] = ly[nl, j]; if (ly[nl, j] > by1[nl]) by1[nl] = ly[nl, j]
        }
      }
    }
    r = (getline line < f)
  }
  close(f)
  dbg("lk tile " (tlev == 1 ? "" : tlev "/") tix "/" tiy " links " nl)
}

# 한 점 매칭: 돌려주는 값 = 제한(30~110) 또는 0(모름)
function match_pt(lon, lat, hd,   qx, qy, kx, ky, R, k, j, x1, y1, x2, y2, ax, ay, bx, by, L, u, d, sh, best, bestd, bests, conflict, other, cv) {
  qx = (lon - tix * tlev / 100) * 100000; qy = (lat - tiy * tlev / 100) * 100000
  kx = 1.11320 * cos(lat * 3.14159265 / 180); ky = 1.10574         # 1e-5도 → m
  R = RADIUS / ky + 2
  bestd = RADIUS + 1; bests = -1; conflict = 0; cf_on = 0
  for (k = 1; k <= nl; k++) {
    # 링크 범위 밖이면 그 링크의 어떤 구간도 아래 구간 범위 검사를 통과하지 못한다(결과는 같고 계산만 줄어듦)
    if (bx0[k] - R > qx || bx1[k] + R < qx || by0[k] - R > qy || by1[k] + R < qy) continue
    for (j = 1; j < lnp[k]; j++) {
      x1 = lx[k, j]; y1 = ly[k, j]; x2 = lx[k, j + 1]; y2 = ly[k, j + 1]
      if ((x1 < x2 ? x1 : x2) - R > qx || (x1 > x2 ? x1 : x2) + R < qx) continue
      if ((y1 < y2 ? y1 : y2) - R > qy || (y1 > y2 ? y1 : y2) + R < qy) continue
      ax = (x2 - x1) * kx; ay = (y2 - y1) * ky; bx = (qx - x1) * kx; by = (qy - y1) * ky
      L = ax * ax + ay * ay; u = (L == 0) ? 0 : (ax * bx + ay * by) / L
      if (u < 0) u = 0; if (u > 1) u = 1
      d = sqrt((bx - u * ax) ^ 2 + (by - u * ay) ^ 2)
      if (d > RADIUS) continue
      if (lflag[k]) conflict = 1
      if (L == 0) continue
      sh = bearing(ax, ay)
      if (hdiff(sh, hd) > HDGTOL) continue
      # 후보별로 가장 가까운 구간의 거리와, 그 점이 링크의 끝점(첫 구간의 시작 또는 마지막 구간의 끝)인지
      if (!(k in cand) || d < cd[k]) { cd[k] = d; ce[k] = ((j == 1 && u == 0) || (j == lnp[k] - 1 && u == 1)) ? 1 : 0 }
      cand[k] = 1
      if (d < bestd) { bestd = d; bests = lspd[k]; best = k }
    }
  }
  if (bests < 0) { last_why = "no-link"; clear_cand(); return 0 }
  if (conflict && OVERLAP == "strict") { last_why = "overlap"; clear_cand(); return 0 }
  other = 0
  for (k = 1; k <= nl; k++) if ((k in cand) && k != best && lspd[k] > 0 && lspd[k] != bests) other = 1
  if (other) {
    cv = 0
    if (CONFLICT == "chain" || DEBUG) cv = lk_chain()
    clear_cand()
    if (CONFLICT == "chain" && chain_why != "none") {
      if (cv == 0) { last_why = "unknown-link"; return 0 }
      last_why = "ok-" chain_why; return cv
    }
    if (CONFLICT == "chain") cf_on = 1
    last_why = "conflict-limit"; return 0
  }
  if (bests > 0 && llan[best] > 0 && navi_lanes > 0 && now - navi_lanes_t <= 3) { if (llan[best] == navi_lanes) nlan_ok++; else nlan_ne++ }
  clear_cand()
  if (bests == 0) { last_why = "unknown-link"; return 0 }
  last_why = "ok " int(bestd + 0.5) "m"
  return bests + 0
}
# 겹친 후보 좁히기. 돌려주는 값 = 남은 후보가 뜻을 같이한 제한(0 = 제한을 모르는 링크), chain_why = interior | lanes | none
function lk_chain(   k, n, nI, nJ, v, same, nlv, txt) {
  nlv = (navi_lanes > 0 && now - navi_lanes_t <= 3) ? navi_lanes : 0
  nI = 0; txt = ""
  for (k = 1; k <= nl; k++) if (k in cand) {
    use[k] = 1; if (!ce[k]) nI++
    if (DEBUG) txt = txt (txt == "" ? "" : ",") lspd[k] "/" int(cd[k] * 10 + 0.5) "/" llan[k] "/" ce[k]
  }
  chain_why = "none"; v = 0
  # 1) 링크 중간에 걸린 후보만
  if (nI > 0) for (k in use) if (ce[k]) delete use[k]
  for (k in cfv) delete cfv[k]
  cf_low = 0
  for (k in use) if (lspd[k] + 0 > 0) { cfv[lspd[k] + 0] = 1; if (cf_low == 0 || lspd[k] + 0 < cf_low) cf_low = lspd[k] + 0 }
  same = 1; n = 0
  for (k in use) { if (n == 0) v = lspd[k] + 0; else if (lspd[k] + 0 != v) same = 0; n++ }
  if (same && nI > 0) chain_why = "interior"
  else if (nlv > 0) {
    # 2) 내비 차로 수와 같은 후보만
    nJ = 0
    for (k in use) if (llan[k] == nlv) nJ++
    if (nJ > 0) {
      for (k in use) if (llan[k] != nlv) delete use[k]
      same = 1; n = 0
      for (k in use) { if (n == 0) v = lspd[k] + 0; else if (lspd[k] + 0 != v) same = 0; n++ }
      if (same) chain_why = (cur > 0 && v <= cur) ? "lanes" : "lanescap"
    }
  }
  for (k in use) delete use[k]
  if (chain_why == "none") v = 0
  if (DEBUG) dbg("lk cf nl=" nlv " chain=" v "/" chain_why " c=" txt)
  if (chain_why == "lanescap") { chain_why = "none"; v = 0 }
  return v + 0
}
# 내비의 현재 차로 수(CoNA [ENGINE][POS] ... Lane : n). 지금까지 본 값은 1~5뿐이라 0이나 9 이상은 모름으로 친다.
function lk_lane(   i, v) {
  i = index($0, "Lane : ")
  if (i == 0) return
  v = substr($0, i + 7) + 0
  if (v >= 1 && v <= 8) { navi_lanes = v; navi_lanes_t = now } else navi_lanes = 0
}
function clear_cand(   k) { for (k in cand) delete cand[k] }

# 채택 규칙
function valid(v) { return v >= 30 && v <= 110 && v % 10 == 0 }
function on_fix(t, v) {
  v += 0
  last_fix = t
  if (!valid(v)) {
    cand_v = 0
    # 내린 값이 겹친 후보에 아직 있으면 유지(cf_on은 CONFLICT=chain에서 풀리지 않은 겹침일 때만 1)
    if (cur > 0 && dem && cf_on && (cur in cfv)) { last_match = t; return }
    if (cur > 0 && t - last_match > LK_LOST) {
      if (cf_on && cf_low > 0 && cf_low <= cur) {
        dbg("lk demote " cur " -> " cf_low)
        cur = cf_low; dem = 1; last_match = t; ndem++
      } else { dbg("lk drop " cur " (lost)"); cur = 0; dem = 0 }
    }
    return
  }
  last_match = t
  if (v == cur) { cand_v = 0; dem = 0; return }
  if (v != cand_v) { cand_v = v; cand_t = t; return }
  # 낮아짐(채택 값보다 작음)은 같은 값 두 표본이면 바로, 높아짐(모름에서 처음 포함)은 LK_HOLD초 (11-30)
  if ((cur > 0 && v < cur) || t - cand_t >= LK_HOLD) { dbg("lk adopt " v " (was " cur ")"); cur = v; cand_v = 0; dem = 0 }
}
function value_now(t) {
  if (t - last_fix > LK_STALE) return 0
  if (cur > 0 && t - last_match > LK_LOST) return 0
  return cur
}

# 위치 한 줄(CoNA [ENGINE][POS_15]) 처리. limit.awk v1의 본문과 같다.
function lk_pos(   p, q, c, lon, lat, dx, dy, step, dt, spd, hd, ix, iy, mv) {
  p = index($0, "("); q = index($0, ")")
  if (!(p > 0 && q > p)) return
  split(substr($0, p + 1, q - p - 1), c, ",")
  lon = (c[1] + 0) / 360000; lat = (c[2] + 0) / 360000
  if (!(lon > 120 && lat > 30)) return
  if (have_prev) {
    dx = (lon - plon) * 111320 * cos(lat * 3.14159265 / 180); dy = (lat - plat) * 110574
    step = sqrt(dx * dx + dy * dy); dt = now - pfix_t
    spd = (dt > 0) ? step / dt : 0
    moving = (spd >= MINSPD)
    if (spd < MINSPD) {
      last_fix = now
      if (cur > 0) last_match = now               # 정차 중: 직전 값 유지
    } else {
      hd = bearing(dx, dy)
      ix = int(lon * 100); iy = int(lat * 100)
      if (int(ix / tlev) != tix || int(iy / tlev) != tiy) load_tile(ix, iy)
      mv = match_pt(lon, lat, hd)
      if (mv != lastv || last_why != lastwhy) { dbg("lk match " mv " " last_why); lastv = mv; lastwhy = last_why }
      on_fix(now, mv)
    }
  } else last_fix = now
  plon = lon; plat = lat; pfix_t = now; have_prev = 1
}

# 1초에 한 번: 지금 채워도 되는 값을 정하고 통계를 센다
function lk_tick(   s, fv, mv) {
  s = int(now)
  if (s == lk_sec) return
  lk_sec = s; fv = value_now(now)
  if (fv != fill_v) { dbg("fill limit " fill_v " -> " fv); fill_v = fv; mark() }
  nsec++; mv = (moving && now - last_fix <= LK_STALE); if (mv) nmov++; if (mv && fv > 0) nfill++
  if (fv > 60) { over60++; if (fv > max60) max60 = fv }
  if (STATFILE != "" && s - stat_t >= 60) {
    stat_t = s
    print "run " (MARK == "" ? "-" : MARK) " secs " nsec " moving " nmov " filled " nfill " over60 " over60 " max " max60 " lanes " nlan_ok " " nlan_ne " dem " ndem > STATFILE; close(STATFILE)
  }
}

function emit(   sdi, lim, dist, bt, bs, bd, pt, pd, rl, rc, js, nrep, camv, tc, zv, zl, tz, who, bdist, tb, tm) {
  if (!live) { last_emit = now; dirty = 0; return }
  sdi = -1; lim = 0; dist = 0; bt = -1; bs = 0; bd = 0; pt = -1; pd = 0
  rc = (link_class == 1) ? 1 : 5

  # 후보 1: 카메라(제한이 있고 거리 > 0일 때만: 당근은 거리 0 카메라로 안 줄임). 구간단속 중(1)은 평평, 나머지는 곡선
  camv = 0; tc = 0
  if (cam_on && cam_limit > 0 && cam_dist > 0) {
    camv = 1
    tc = (cam_ct == 1) ? cam_limit * CR_SF / 100 : curve(cam_dist, cam_limit * CR_SF / 100, CR_END)
  }
  # 후보 2: 보호구역 상한(ZONE_CAM=0이면 제한 있는 카메라가 없을 때만)
  zv = 0; zl = 0; tz = 0
  if (zone && SCHOOL_CAP > 0 && (ZONE_CAM || !camv)) { zv = 1; zl = zone_limit(); tz = zl * CR_SF / 100 }
  who = "none"
  if (camv && (!zv || tc <= tz)) who = "camera"
  else if (zv) who = "zone"
  # 후보 3: 방지턱(순정이 알려 주는 중 -> 아니면 구역 안 앞길 목록과 기억한 것 중 가까운 쪽)
  bdist = -1
  if (safe_on && safe_type == 1) bdist = safe_dist
  else {
    if (HZ && zone && hz_ok && (hz_x = hz_ahead()) >= 0) {
      bdist = int(hz_x)
      if (!hz_used) { dbg("horizon: bump in school zone at " bdist " m"); hz_used = 1 }
    }
    if (bmem_on && (bdist < 0 || (int(bmem_d) < bdist && int(bmem_d) > BUMP_END))) bdist = int(bmem_d)
  }
  if (bdist < 0 || !(HZ && zone)) hz_used = 0
  if (bdist > BUMP_END && rc > 1) {
    pt = 22; pd = bdist
    if (who != "none") {   # 올릴 때는 3 km/h 이상 낮아야, 내릴 때는 다른 후보가 더 낮아지면 곧바로(뒤에 뜬 카메라도 비교)
      tb = curve(bdist, BUMP_SPEED, BUMP_TIME); tm = (who == "camera") ? tc : tz
      if (!bmain && tb <= tm - BUMP_MARGIN) { bmain = 1; dbg("bump main on: bump " int(tb) " < " who " " int(tm) " at " bdist " m") }
      else if (bmain && tm < tb) { bmain = 0; dbg("bump main off (" who " " int(tm) " < bump " int(tb) " at " bdist " m)") }
    }
  } else if (bmain) { bmain = 0; dbg("bump main off (" (bdist < 0 ? "gone" : "end") ")") }
  if (bmain) who = "bump"
  if (who != main_who) { dbg("main " main_who " -> " who); main_who = who }

  if (who == "camera") {
    lim = cam_limit; dist = cam_dist
    if (cam_ct == 1) {            # 구간단속 구간 중: 남은 구간 길이
      sdi = 4; bt = 2; bs = cam_limit; bd = cam_dist
    } else if (cam_ct == 120) {   # 구간단속 시작 지점 접근
      sdi = 2; bt = 1; bs = cam_limit; bd = cam_dist
    } else if (cam_ct == 100) {   # 고정식 과속
      sdi = 1
    } else if (cam_ct == 6 || cam_ct == 7) {  # 과속+신호위반(7은 보호구역 안)
      sdi = 0
    } else {                      # 모르는 종류: 과속 카메라로 취급(제한속도가 있을 때만 의미가 있다)
      sdi = 1
    }
  } else if (who == "zone") {
    # 보호구역: 당근의 구간단속 처리로 상한을 유지시킨다
    sdi = 4; lim = zl; dist = SCHOOL_HOLD; bt = 2; bs = zl; bd = SCHOOL_HOLD
  }

  rl = UNKNOWN_LIMIT
  if (road_limit > 0) rl = road_limit
  else if (FILL && fill_v >= 30 && fill_v <= FILL_MAX) rl = fill_v

  js = "{\"nRoadLimitSpeed\":" rl ",\"roadcate\":" rc
  js = js ",\"nSdiType\":" sdi ",\"nSdiSpeedLimit\":" lim ",\"nSdiDist\":" dist ",\"nSdiSection\":-1"
  js = js ",\"nSdiBlockType\":" bt ",\"nSdiBlockSpeed\":" bs ",\"nSdiBlockDist\":" bd
  js = js ",\"nSdiPlusType\":" pt ",\"nSdiPlusSpeedLimit\":0,\"nSdiPlusDist\":" pd
  js = js ",\"nSdiPlusBlockType\":-1,\"nSdiPlusBlockSpeed\":0,\"nSdiPlusBlockDist\":0"
  js = js ",\"nTBTTurnType\":-1,\"nTBTDist\":0,\"nTBTTurnTypeNext\":-1,\"nTBTDistNext\":0"
  js = js ",\"nGoPosDist\":0,\"nGoPosTime\":0,\"szPosRoadName\":\"\""
  if (speed >= 0) js = js ",\"nPosSpeed\":" speed
  js = js "}"
  if (WRAP) js = "{\"rgdata\":" js "}"
  nrep = (RL_BURST > 1 && rl != rl_sent) ? RL_BURST : 1
  if (nrep > 1) dbg("road limit sent " rl_sent " -> " rl " x" nrep)
  rl_sent = rl
  for (; nrep > 0; nrep--) print js
  fflush()
  last_emit = now; dirty = 0
}

BEGIN {
  if (SCHOOL_CAP == "") SCHOOL_CAP = 40
  if (SCHOOL_HOLD == "") SCHOOL_HOLD = 150
  if (ZONE_MAX == "") ZONE_MAX = 50
  if (ZONE_CAM == "") ZONE_CAM = 0
  if (CR_SF == "") CR_SF = 105
  if (CR_DECEL == "") CR_DECEL = 120
  if (CR_END == "") CR_END = 7
  if (BUMP_SPEED == "") BUMP_SPEED = 20
  if (BUMP_TIME == "") BUMP_TIME = 1
  if (BUMP_END == "") BUMP_END = 2
  if (BUMP_MARGIN == "") BUMP_MARGIN = 3
  if (BMEM_MAX == "") BMEM_MAX = 150
  if (BMEM_SEC == "") BMEM_SEC = 40
  if (ZONE_MAP == "") ZONE_MAP = 0
  if (BMEM_SCALE == "") BMEM_SCALE = 0.95
  ZONE_MAX += 0; ZONE_CAM += 0; CR_SF += 0; CR_DECEL += 0; CR_END += 0; BUMP_SPEED += 0; BUMP_TIME += 0; BUMP_END += 0
  BUMP_MARGIN += 0; BMEM_MAX += 0; BMEM_SEC += 0; BMEM_SCALE += 0; ZONE_MAP += 0
  zone_cam = 0; zone_lim_v = -1; bmem_on = 0; bmem_d = 0; bmem_t = 0; bmem_lt = 0; bmain = 0; main_who = "none"
  if (HZ == "") HZ = 1
  if (HZ_GAP == "") HZ_GAP = 3.5
  if (HZ_DUP == "") HZ_DUP = 15
  if (HZ_KEEP == "") HZ_KEEP = 30
  if (HZ_PAST == "") HZ_PAST = 0
  HZ += 0; HZ_GAP += 0; HZ_DUP += 0; HZ_KEEP += 0; HZ_PAST += 0
  hz_ok = 0; hz_n = 0; hz_odo = 0; hz_pos_t = 0; hz_pi = 0; hz_cc_pos = -1; hz_cc_long = -1; hz_used = 0; hz_mv_t = 0
  if (UNKNOWN_LIMIT == "") UNKNOWN_LIMIT = 0
  if (HB == "") HB = 1
  if (RL_BURST == "") RL_BURST = 6
  RL_BURST += 0; rl_sent = -1; cona_k = ""
  if (STALE == "") STALE = 4
  if (ZONE_OFF == "") ZONE_OFF = 1
  if (DBGFILE == "") DEBUG = 0
  live = (MARK == "") ? 1 : 0
  if (FILL == "") FILL = 1
  if (FILL_MAX == "") FILL_MAX = 60
  FILL += 0; FILL_MAX += 0; fill_v = 0
  if (LK_HOLD == "") LK_HOLD = 3
  if (LK_LOST == "") LK_LOST = 5
  if (LK_STALE == "") LK_STALE = 3
  if (MINSPD == "") MINSPD = 1.5
  if (RADIUS == "") RADIUS = 20
  if (HDGTOL == "") HDGTOL = 45
  if (OVERLAP == "") OVERLAP = "limit"
  LK_HOLD += 0; LK_LOST += 0; LK_STALE += 0; MINSPD += 0; RADIUS += 0; HDGTOL += 0
  LK = (FILL && TILES != "") ? 1 : 0
  if (TLEVELS == "") TLEVELS = "4 2 1"
  ntlev = split(TLEVELS, tlevs, " "); for (i = 1; i <= ntlev; i++) tlevs[i] += 0
  if (WRAP == "") WRAP = 1
  WRAP += 0
  if (CONFLICT == "") CONFLICT = "legacy"
  navi_lanes = 0; navi_lanes_t = -1000; nlan_ok = 0; nlan_ne = 0; chain_why = "none"
  cf_on = 0; cf_low = 0; dem = 0; ndem = 0
  tlev = 1
  tix = -1; tiy = -1; nl = 0; cur = 0; cand_v = 0; last_fix = -1000; last_match = -1000; have_prev = 0; lk_sec = -1
  over60 = 0; max60 = 0; stat_t = 0; nsec = 0; nmov = 0; nfill = 0; moving = 0
  SCHOOL_CAP += 0; SCHOOL_HOLD += 0; UNKNOWN_LIMIT += 0; HB += 0; STALE += 0; ZONE_OFF += 0
  speed = -1; link_class = 0; road_limit = 0
  cam_on = 0; safe_on = 0; zone = 0; zone_none_t = 0
  last_t = 0; day_off = 0; last_emit = 0; dirty = 0; stop_t = 0
}

{
  # 시각: logcat -v time / threadtime 모두 둘째 칸이 "HH:MM:SS.mmm"
  # CoNA 줄은 입력의 3분의 2다(주행 중 초당 수십 줄). 쓰는 것은 위치 줄뿐이고, 그 밖에는 내비 줄이 없을 때(정차 등)
  # 시계 노릇만 한다. 그래서 위치 줄과 "0.5초마다 처음 온 줄"만 남기고 나머지는 시각을 풀기 전에 버린다.
  # threadtime은 여섯째 칸이 꼬리표, time은 셋째 칸이 "I/CoNA" 꼴
  cona = ($6 == "CoNA" || substr($3, 2, 5) == "/CoNA")
  if (cona) {
    ck = substr($2, 1, 8) (substr($2, 10, 1) < "5" ? "a" : "b")
    if (ck == cona_k && index($0, "[POS_15]") == 0) { if (LK && live && index($0, "[ENGINE][POS]") > 0) lk_lane(); next }
    cona_k = ck
  }
  if ($2 !~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/) next
  now = tsec($2); last_t = now
  if (!live && index($0, MARK) > 0) { live = 1; dbg("mark seen: sending from here"); mark() }
}

# 표시 줄 전의 위치는 쓰지 않는다(버퍼에 남은 지난 위치로 칸 파일을 읽지 않게)
cona {
  if (LK && live) {
    if (index($0, "[POS_15]") > 0) lk_pos()
    else if (index($0, "[ENGINE][POS]") > 0) lk_lane()     # 0.5초 구간의 첫 CoNA 줄로 남은 경우(나머지는 위 거르기에서 읽는다)
  }
}

!cona && index($0, "updateAlertMainSafeInfo") > 0 {
  t = br($0, "_type"); st = br($0, "safeType"); rd = br($0, "remainDist")
  if (t == "" || st == "" || rd == "") next
  t += 0; st += 0; rd += 0
  if (t == 2 || st == 0) {
    # 항목 없음: 통과와 취소가 같은 모양이다. 어느 쪽이든 내린다.
    if (safe_on && safe_type == 1 && safe_dist <= 15 && hz_n > 0) hz_pass()
    if (safe_on) safe_clear(safe_dist <= 15 ? "passed" : "cancelled")
    if (zone && zone_none_t == 0) zone_none_t = now
    if (bmem_on) bmem_drop("item none")
  } else {
    if (safe_on && safe_type == 1 && st != 1 && safe_dist <= 15 && hz_n > 0) hz_pass()
    if (safe_on && safe_type == 1 && st == 13) {
      if (safe_dist <= BMEM_MAX && speed >= 0) {
        bmem_drop("replaced"); bmem_on = 1; bmem_d = safe_dist; bmem_t = now; bmem_lt = (now - safe_t <= 1) ? safe_t : now
        dbg("bump remembered (1 -> 13 at " safe_dist " m)")
      } else dbg("bump not remembered (" safe_dist " m, speed " speed ")")
    } else if (st == 1 && bmem_on) bmem_drop("new bump")
    if (!safe_on || safe_type != st) dbg("safe item on: type " st ", " rd " m")
    safe_on = 1; safe_type = st; safe_dist = rd; safe_t = now
    if (st == 13) {
      if (!zone) {
        dbg("school zone: inside")
        if (cam_on && cam_limit > 0 && cam_limit <= SCHOOL_CAP) zone_cam = cam_limit
      }
      zone = 1; zone_none_t = 0; zone_t = now
    } else if (zone) {
      zone_none_t = 0; zone_t = now   # 구역 안에서 다른 항목(방지턱 등)이 칸을 차지한 동안은 구역 상태를 유지
    }
  }
  mark()
}

!cona && index($0, "updateAlertMainCameraInfo") > 0 {
  t = br($0, " type"); ct = br($0, "cameraType"); sl = br($0, "speedLimit"); rd = br($0, "remainDist")
  if (t == "" || ct == "" || sl == "" || rd == "") next
  t += 0; ct += 0; sl += 0; rd += 0
  if (t == 10 || ct == 0) {
    if (cam_on) cam_clear(cam_dist <= 15 ? "passed" : "cancelled")
  } else {
    if (!cam_on || cam_ct != ct || cam_limit != sl) dbg("camera on: cameraType " ct ", limit " sl ", " rd " m")
    cam_on = 1; cam_ct = ct; cam_limit = sl; cam_dist = rd; cam_t = now
    if (zone && sl > 0 && sl <= ZONE_MAX && (sl <= SCHOOL_CAP || rd <= 15) && (zone_cam == 0 || sl < zone_cam)) zone_cam = sl
  }
  mark()
}

!cona && index($0, "updateAlertSubCameraInfo") > 0 {
  # 한 주기(약 0.6초)의 마지막 줄: 여기서 한 번 보낸다
  if (dirty) emit()
}

!cona && index($0, "updateSLIFNaviInformation") > 0 {
  sl = kv($0, "speedLimit"); lc = kv($0, "linkClass"); ms = kv($0, "mapSource"); te = kv($0, "tollExit")
  if (lc >= 0 && lc != link_class) { dbg("linkClass " link_class " -> " lc); link_class = lc; mark() }
  if (ms == 1 && te != 1) {
    # 지도상 도로 제한속도. 톨게이트 구간(tollExit 1)의 값과 단속 제한(mapSource 2)은 도로 제한으로 쓰지 않는다.
    if (sl != road_limit) { dbg("road limit " road_limit " -> " sl); road_limit = sl; mark() }
  }
}

HZ && !cona && index($0, "NaviCluster.updateSTD_") > 0 {
  if (index($0, "updateSTD_POS_P_Info()") > 0) {
    o = kv($0, "offset"); c = kv($0, "cyclicCounter")
    if (hz_cc_pos >= 0 && c != (hz_cc_pos + 1) % 4) hz_drop("position counter " hz_cc_pos " -> " c)
    hz_cc_pos = c; hz_pi = kv($0, "pathIndex"); hz_pos_t = now
    if (o > 0 || speed <= 10) hz_mv_t = now
    else if (hz_ok && now - hz_mv_t > HZ_GAP) hz_drop("position stuck " int(now - hz_mv_t) " s")
    if (hz_ok && o > 0) { hz_odo += o; if (hz_n > 0) hz_ahead(); if (hz_used) mark() }
  } else if (index($0, "updateSTD_SEG_E_SPEED5_Info()") > 0) {
    if (kv($0, "offset") == 0 && kv($0, "retransmission") == 0) {
      if (!hz_ok) dbg("horizon: new path")
      else if (hz_n > 0) dbg("horizon: new path (dropped " hz_n ")")
      hz_ok = 1; hz_n = 0; hz_odo = 0; hz_cc_long = -1; hz_mv_t = now; hz_pos_t = now
    }
  } else if (index($0, "updateSTD_PROLONG_E_Info()") > 0) {
    c = kv($0, "cyclicCounter")
    if (hz_cc_long >= 0 && c != (hz_cc_long + 1) % 4) hz_drop("profile counter " hz_cc_long " -> " c)
    hz_cc_long = c
    if (hz_ok && kv($0, "value") == 6 && kv($0, "profiletype") == 16 && kv($0, "pathIndex") == hz_pi) {
      o = hz_odo + kv($0, "offset")
      for (i = 1; i <= hz_n; i++) if (hz_b[i] - o <= HZ_DUP && o - hz_b[i] <= HZ_DUP) break
      if (i > hz_n) { hz_n++; hz_b[hz_n] = o; if (zone) mark() }
    }
  }
}

!cona && index($0, "Vehicle Speed Changed to") > 0 {
  i = index($0, "Changed to :")
  if (i > 0) { speed = substr($0, i + 12) + 0 }
}

{
  if (LK && live) lk_tick()

  # 보호구역 상태 해제: "항목 없음"이 ZONE_OFF초 이어지면 구역을 벗어난 것으로 본다
  if (zone && zone_none_t > 0 && now - zone_none_t >= ZONE_OFF) zone_leave("")

  # 앞길 목록: POS가 HZ_GAP초 넘게 없으면 버린다(다음 새 경로까지 없음)
  if (hz_pos_t > 0 && now - hz_pos_t > HZ_GAP) { hz_drop("no position " int(now - hz_pos_t) " s"); hz_pos_t = 0 }

  # 기억한 방지턱: 차속으로 남은 거리를 줄인다
  if (bmem_on) {
    if (speed > 0) bmem_d -= speed / 3.6 * (now - bmem_lt) * BMEM_SCALE
    bmem_lt = now
    if (now - newer(bmem_t, stop_t) > BMEM_SEC) bmem_drop(BMEM_SEC " s")
    else if (bmem_d <= 0) bmem_drop("passed (estimate)")
  }

  # 달리는 중인데 갱신이 끊긴 항목은 내린다(정차 중에는 값이 안 바뀌어 줄이 없으므로 유지).
  # 정차했다 출발한 직후에는 마지막 정차 시각부터 센다(출발하자마자 내려가는 것을 막음).
  if (speed >= 0 && speed <= 5) stop_t = now
  if (speed > 5 || speed < 0) {
    lim_stale = (speed < 0) ? STALE * 2.5 : STALE
    if (cam_on && now - newer(cam_t, stop_t) > lim_stale) { cam_clear("stale"); mark() }
    if (safe_on && now - newer(safe_t, stop_t) > lim_stale) { safe_clear("stale"); mark() }
    if (zone && now - newer(zone_t, stop_t) > lim_stale * 2.5) zone_leave(" (stale)")
  }

  if ((dirty && now - dirty_t >= 0.3) || now - last_emit >= HB) emit()
}
