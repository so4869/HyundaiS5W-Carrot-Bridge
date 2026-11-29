# dn8-bridge v0.5 (2026-11-30): 순정 내비 logcat 줄 -> 당근(carrotpilot) TCP 7712용 JSON 한 줄.
#
# 쓰는 법(차):  M=dn8mark-$$; log -t dn8bridge $M
#               logcat -v threadtime -s ExSL ClusterService SystemService dn8bridge dn8limit | busybox awk -v MARK=$M -f bridge.awk | busybox nc <콤마IP> 7712
# 시험(PC):     awk -v DEBUG=1 -f bridge.awk < 기록.log
#
# 범위(1단계): 가까운 거리 값만 쓴다. 거리 추적 없음.
#   - ExSL [GUIDE] updateAlertMainSafeInfo   : 방지턱(safeType 1) 남은 거리, 보호구역 안 상태(safeType 13)
#   - ExSL [GUIDE] updateAlertMainCameraInfo : 카메라·구간단속 종류, 제한속도, 남은 거리
#   - ClusterService updateSLIFNaviInformation: 도로 제한속도(mapSource 1), 도로 종류(linkClass)
#   - SystemService Vehicle Speed Changed    : 차속(정차 판단용)
#   - dn8limit <값>                          : 헤드유닛의 별도 프로세스가 공공데이터로 찾은 도로 제한속도(아래 FILL)
#   2km 앞 예고(PROLONG), 회전 안내, GreenZone은 이 판에서 읽지 않는다.
#
# 받는 쪽: carrot_man.py carrot_navi_tcp_server -> {"rgdata":{...}} -> carrot_serv.update().
#   - "nRoadLimitSpeed" 키가 있어야 단속·회전 칸을 읽는다. 0을 보내면 당근이 30으로 바꾼다.
#   - 패킷마다 모든 칸을 다시 보낸다(빠진 칸은 당근이 기본값으로 지움).
#   - 약 8초 동안 패킷이 없으면 당근이 외부 내비 연결이 끊긴 것으로 본다 -> HB초마다 한 줄 보낸다.
#
# 설정(-v 로 바꿈):
#   SCHOOL_CAP   보호구역 안 속도 상한 km/h (0 = 끔)                         기본 40
#   SCHOOL_HOLD  상한을 걸 때 보내는 남은 거리 m(매 패킷 다시 채움)            기본 150
#   UNKNOWN_LIMIT 도로 제한속도를 모를 때 보낼 값(0이면 당근이 30으로 처리)    기본 0
#   HB           보내는 최소 주기(초)                                         기본 1
#   STALE        달리는 중 이 초 동안 갱신이 없으면 그 항목을 내림             기본 4
#   ZONE_OFF     보호구역 "항목 없음"이 이 초 이어지면 구역을 벗어난 것으로 봄   기본 1
#   FILL         1이면 내비가 도로 제한속도를 모를 때 dn8limit 값으로 채움(0 = 끔)           기본 1
#   FILL_AGE     dn8limit 값이 이 초보다 오래되면 쓰지 않음                                 기본 3
#   FILL_MAX     dn8limit 값이 이보다 크면 쓰지 않음(아래 설명)                             기본 60
#   MARK         이 문자열이 든 줄이 나올 때까지는 상태만 따라가고 보내지 않음(아래 설명)      기본 없음
#   DEBUG        1이면 상태 변화를 DBGFILE에 덧붙여 적음
#   DBGFILE      디버그 줄을 적을 파일                                         기본 /dev/stderr
#
# MARK: logcat은 시작할 때 버퍼에 남은 지난 줄부터 내보낸다. 그대로 두면 몇십 초 전의 카메라·방지턱이
#   잠깐 다시 전송된다. 시작 직전에 `log -t dn8bridge <표시>`로 로그에 표시를 남기고 그 문자열을 MARK로 주면,
#   표시 줄을 만나기 전까지는 상태만 갱신하고 전송하지 않는다(시계에 의존하지 않음).
#
# FILL: 순정 내비는 시내 도로 대부분에서 제한속도를 주지 않는다(0). 헤드유닛의 다른 프로세스가 내비 위치와
#   공공데이터(표준노드링크)로 제한속도를 찾아 `log -t dn8limit <값>`으로 1초마다 로그에 남기면, 이 스크립트는
#   내비 값이 0일 때만 그 값을 쓴다. 값이 0이거나 30 미만이거나 FILL_MAX 초과이거나 FILL_AGE초보다 오래됐으면 쓰지 않는다
#   (그 프로세스가 죽으면 몇 초 안에 지금과 같은 동작으로 돌아간다). 내비가 준 값은 바꾸지 않는다.
#   FILL_MAX: 내비가 제한속도를 모르는 곳은 내비 도로 등급 0(이면·일반 시내 도로)뿐이었고(주행 기록 교차표),
#   고속·도시고속·간선에서는 내비가 항상 값을 줬다. 그러니 내비가 모르는데 데이터가 70 이상을 주면
#   옆이나 위의 고속 도로 링크에 잘못 붙은 것일 가능성이 높다. 그런 값은 버린다.
#   파일을 읽지 않고 로그 줄로 받는 이유: 이 awk에서 파일 getline이 멈춘다는 보고가 있어 피했다.
#
# busybox 1.8.1 awk에서 돌게 썼다: gensub·strftime·systime·배열 길이·정규식 반복 횟수 {n}을 쓰지 않는다.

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

function emit(   sdi, lim, dist, bt, bs, bd, pt, pd, rl, rc, js) {
  if (!live) { last_emit = now; dirty = 0; return }
  sdi = -1; lim = 0; dist = 0; bt = -1; bs = 0; bd = 0; pt = -1; pd = 0

  if (cam_on) {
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
    if (lim <= 0) { sdi = -1; dist = 0; bt = -1; bs = 0; bd = 0 }
  } else if (zone && SCHOOL_CAP > 0) {
    # 카메라 없는 보호구역: 당근의 구간단속 처리로 상한을 유지시킨다
    sdi = 4; lim = SCHOOL_CAP; dist = SCHOOL_HOLD; bt = 2; bs = SCHOOL_CAP; bd = SCHOOL_HOLD
  }

  if (safe_on && safe_type == 1) { pt = 22; pd = safe_dist }

  rl = UNKNOWN_LIMIT
  if (road_limit > 0) rl = road_limit
  else if (FILL && fill_v >= 30 && fill_v <= FILL_MAX && now - fill_t <= FILL_AGE) rl = fill_v
  rc = (link_class == 1) ? 1 : 5

  js = "{\"rgdata\":{\"nRoadLimitSpeed\":" rl ",\"roadcate\":" rc
  js = js ",\"nSdiType\":" sdi ",\"nSdiSpeedLimit\":" lim ",\"nSdiDist\":" dist ",\"nSdiSection\":-1"
  js = js ",\"nSdiBlockType\":" bt ",\"nSdiBlockSpeed\":" bs ",\"nSdiBlockDist\":" bd
  js = js ",\"nSdiPlusType\":" pt ",\"nSdiPlusSpeedLimit\":0,\"nSdiPlusDist\":" pd
  js = js ",\"nSdiPlusBlockType\":-1,\"nSdiPlusBlockSpeed\":0,\"nSdiPlusBlockDist\":0"
  js = js ",\"nTBTTurnType\":-1,\"nTBTDist\":0,\"nTBTTurnTypeNext\":-1,\"nTBTDistNext\":0"
  js = js ",\"nGoPosDist\":0,\"nGoPosTime\":0,\"szPosRoadName\":\"\""
  if (speed >= 0) js = js ",\"nPosSpeed\":" speed
  js = js "}}"
  print js
  fflush()
  last_emit = now; dirty = 0
}

BEGIN {
  if (SCHOOL_CAP == "") SCHOOL_CAP = 40
  if (SCHOOL_HOLD == "") SCHOOL_HOLD = 150
  if (UNKNOWN_LIMIT == "") UNKNOWN_LIMIT = 0
  if (HB == "") HB = 1
  if (STALE == "") STALE = 4
  if (ZONE_OFF == "") ZONE_OFF = 1
  if (DBGFILE == "") DBGFILE = "/dev/stderr"
  live = (MARK == "") ? 1 : 0
  if (FILL == "") FILL = 1
  if (FILL_AGE == "") FILL_AGE = 3
  if (FILL_MAX == "") FILL_MAX = 60
  FILL += 0; FILL_AGE += 0; FILL_MAX += 0; fill_v = 0; fill_t = 0
  SCHOOL_CAP += 0; SCHOOL_HOLD += 0; UNKNOWN_LIMIT += 0; HB += 0; STALE += 0; ZONE_OFF += 0
  speed = -1; link_class = 0; road_limit = 0
  cam_on = 0; safe_on = 0; zone = 0; zone_none_t = 0
  last_t = 0; day_off = 0; last_emit = 0; dirty = 0; stop_t = 0
}

{
  # 시각: logcat -v time / threadtime 모두 둘째 칸이 "HH:MM:SS.mmm"
  if ($2 !~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/) next
  now = tsec($2); last_t = now
  if (!live && index($0, MARK) > 0) { live = 1; dbg("mark seen: sending from here"); mark() }
}

index($0, "updateAlertMainSafeInfo") > 0 {
  t = br($0, "_type"); st = br($0, "safeType"); rd = br($0, "remainDist")
  if (t == "" || st == "" || rd == "") next
  t += 0; st += 0; rd += 0
  if (t == 2 || st == 0) {
    # 항목 없음: 통과와 취소가 같은 모양이다. 어느 쪽이든 내린다.
    if (safe_on) safe_clear(safe_dist <= 15 ? "passed" : "cancelled")
    if (zone && zone_none_t == 0) zone_none_t = now
  } else {
    if (!safe_on || safe_type != st) dbg("safe item on: type " st ", " rd " m")
    safe_on = 1; safe_type = st; safe_dist = rd; safe_t = now
    if (st == 13) {
      if (!zone) dbg("school zone: inside")
      zone = 1; zone_none_t = 0; zone_t = now
    } else if (zone) {
      zone_none_t = 0; zone_t = now   # 구역 안에서 다른 항목(방지턱 등)이 칸을 차지한 동안은 구역 상태를 유지
    }
  }
  mark()
}

index($0, "updateAlertMainCameraInfo") > 0 {
  t = br($0, " type"); ct = br($0, "cameraType"); sl = br($0, "speedLimit"); rd = br($0, "remainDist")
  if (t == "" || ct == "" || sl == "" || rd == "") next
  t += 0; ct += 0; sl += 0; rd += 0
  if (t == 10 || ct == 0) {
    if (cam_on) cam_clear(cam_dist <= 15 ? "passed" : "cancelled")
  } else {
    if (!cam_on || cam_ct != ct || cam_limit != sl) dbg("camera on: cameraType " ct ", limit " sl ", " rd " m")
    cam_on = 1; cam_ct = ct; cam_limit = sl; cam_dist = rd; cam_t = now
  }
  mark()
}

index($0, "updateAlertSubCameraInfo") > 0 {
  # 한 주기(약 0.6초)의 마지막 줄: 여기서 한 번 보낸다
  if (dirty) emit()
}

index($0, "updateSLIFNaviInformation") > 0 {
  sl = kv($0, "speedLimit"); lc = kv($0, "linkClass"); ms = kv($0, "mapSource"); te = kv($0, "tollExit")
  if (lc >= 0 && lc != link_class) { dbg("linkClass " link_class " -> " lc); link_class = lc; mark() }
  if (ms == 1 && te != 1) {
    # 지도상 도로 제한속도. 톨게이트 구간(tollExit 1)의 값과 단속 제한(mapSource 2)은 도로 제한으로 쓰지 않는다.
    if (sl != road_limit) { dbg("road limit " road_limit " -> " sl); road_limit = sl; mark() }
  }
}

index($0, "dn8limit") > 0 {
  i = index($0, "dn8limit:")
  if (i > 0) {
    v = substr($0, i + 9) + 0
    if (v != fill_v) { dbg("fill limit " fill_v " -> " v); mark() }
    fill_v = v; fill_t = now
  }
}

index($0, "Vehicle Speed Changed to") > 0 {
  i = index($0, "Changed to :")
  if (i > 0) { speed = substr($0, i + 12) + 0 }
}

{
  # 보호구역 상태 해제: "항목 없음"이 ZONE_OFF초 이어지면 구역을 벗어난 것으로 본다
  if (zone && zone_none_t > 0 && now - zone_none_t >= ZONE_OFF) { zone = 0; zone_none_t = 0; dbg("school zone: left"); mark() }

  # 달리는 중인데 갱신이 끊긴 항목은 내린다(정차 중에는 값이 안 바뀌어 줄이 없으므로 유지).
  # 정차했다 출발한 직후에는 마지막 정차 시각부터 센다(출발하자마자 내려가는 것을 막음).
  if (speed >= 0 && speed <= 5) stop_t = now
  if (speed > 5 || speed < 0) {
    lim_stale = (speed < 0) ? STALE * 2.5 : STALE
    if (cam_on && now - newer(cam_t, stop_t) > lim_stale) { cam_clear("stale"); mark() }
    if (safe_on && now - newer(safe_t, stop_t) > lim_stale) { safe_clear("stale"); mark() }
    if (zone && now - newer(zone_t, stop_t) > lim_stale * 2.5) { zone = 0; zone_none_t = 0; dbg("school zone: left (stale)"); mark() }
  }

  if ((dirty && now - dirty_t >= 0.3) || now - last_emit >= HB) emit()
}
