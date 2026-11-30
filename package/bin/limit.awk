# dn8-limit v1 (2026-11-30): 순정 내비 위치(CoNA [ENGINE][POS_15]) + 공공 표준노드링크 칸 파일 → 도로 제한속도.
#
# 쓰는 법(차):  M=dn8lmark-$$; log -t dn8lmark $M
#               logcat -v threadtime -s CoNA dn8lmark | busybox awk -v MARK=$M -v TILES=<칸폴더> -f limit.awk \
#                 | while read v; do log -t dn8limit "$v"; done
#   1초마다 한 줄: "지금 채워도 되는 제한속도"(km/h), 모르면 0. 브리지(bridge.awk v0.4)는 내비 값이 0일 때만 이 값을 쓴다.
# 시험(PC):     awk -v TILES=tiles -f limit.awk < 기록.log
#
# 매칭(위치 한 점마다):
#   진행 방향 차 45° 이내이고 20m 이내인 링크 중 가장 가까운 것. 제한이 0(모름·주차장 등)이면 모름.
#   20m 안에 같은 방향인데 제한이 다른 링크가 있으면 모름(고가·지하차도·측도처럼 겹친 도로를 잘못 고르는 것 방지).
#   OVERLAP=strict 이면 추가로, 20m 안에 겹친 구간 표시(ROAD_TYPE/MULTI_LINK/CONNECT) 링크가 하나라도 있으면 모름.
#     (기본 limit: 서울 큰길은 중앙버스차로 때문에 같은 제한의 링크가 겹쳐 있어 strict면 대부분 모름이 됨, 11-30 재생)
# 채택 규칙(relay.py와 같음):
#   더 높은 값(모름에서 처음 채택 포함)은 같은 값이 HOLD초 이어져야 채택, 더 낮은 값은 같은 값 두 표본(약 1초)이면 채택
#   (틀려도 낮은 쪽이 안전, 11-30). 맞는 링크가 LOST초 없으면 버림. 위치가 STALE초 넘게 안 오면 0.
#   속도가 MINSPD m/s 미만이면 방향을 못 믿으니 새로 찾지 않고 직전 값 유지. 30~110의 10 단위만.
#
# 설정(-v): TILES(칸 폴더, 필수), MARK(시작 표시, 없으면 바로 시작), DEBUG(1이면 DBGFILE에 판단 기록),
#           DBGFILE(기본 /dev/stderr), HOLD(3), LOST(5), STALE(3), MINSPD(1.5), RADIUS(20), HDGTOL(45),
#           OVERLAP(limit | strict, 아래 매칭 설명),
#           STATFILE(있으면 1분마다 덮어씀: "run <MARK> secs <s> moving <s> filled <s> over60 <s> max <값>".
#             secs = 낸 초, moving = 그중 위치가 새것이고 MINSPD 이상인 초, filled = 그중 값이 0이 아닌 초(실차 채움률),
#             over60 = 60 넘는 값을 낸 초(브리지 상한 FILL_MAX가 버리는 양), max = 그 최댓값. 위치는 적지 않는다(11-30).
#             실행마다 새로 시작하며, 서비스(limit.sh)가 다음 시작 때 지난 실행의 줄을 limit_stat.log에 덧붙인다)
# busybox 1.8.1 awk에서 돌게 썼다: gensub·strftime·systime·배열 길이·atan2(차에서 죽음)를 쓰지 않는다.
# 파일은 getline < 파일 로 읽고(차에서 정상 확인 11-30), 연 적 없는 파일은 close() 하지 않는다.

function dbg(m) { if (DEBUG) { print "# " $1 " " $2 " " m >> DBGFILE; close(DBGFILE) } }
function tsec(t,   h, m, s) { h = substr(t, 1, 2) + 0; m = substr(t, 4, 2) + 0; s = substr(t, 7) + 0; return h * 3600 + m * 60 + s }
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
function load_tile(ix, iy,   f, line, n, a, k, j, r) {
  nl = 0; tix = ix; tiy = iy
  f = TILES "/" ix "/" iy ".t"
  r = (getline line < f)
  if (r <= 0) { dbg("tile " ix "/" iy " none"); return }
  while (r > 0) {
    n = split(line, a, " ")
    if (n >= 6) {
      nl++; lspd[nl] = a[1] + 0; lflag[nl] = a[2] + 0; lnp[nl] = int((n - 2) / 2)
      for (j = 1; j <= lnp[nl]; j++) { lx[nl, j] = a[1 + 2 * j] + 0; ly[nl, j] = a[2 + 2 * j] + 0 }
    }
    r = (getline line < f)
  }
  close(f)
  dbg("tile " ix "/" iy " links " nl)
}

# 한 점 매칭: 돌려주는 값 = 제한(30~110) 또는 0(모름)
function match_pt(lon, lat, hd,   qx, qy, kx, ky, R, k, j, x1, y1, x2, y2, ax, ay, bx, by, L, u, d, sh, best, bestd, bests, conflict, other) {
  qx = (lon - tix / 100) * 100000; qy = (lat - tiy / 100) * 100000
  kx = 1.11320 * cos(lat * 3.14159265 / 180); ky = 1.10574         # 1e-5도 → m
  R = RADIUS / ky + 2
  bestd = RADIUS + 1; bests = -1; conflict = 0
  for (k = 1; k <= nl; k++) {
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
      cand[k] = 1
      if (d < bestd) { bestd = d; bests = lspd[k]; best = k }
    }
  }
  if (bests < 0) { last_why = "no-link"; clear_cand(); return 0 }
  if (conflict && OVERLAP == "strict") { last_why = "overlap"; clear_cand(); return 0 }
  other = 0
  for (k = 1; k <= nl; k++) if ((k in cand) && k != best && lspd[k] > 0 && lspd[k] != bests) other = 1
  clear_cand()
  if (other) { last_why = "conflict-limit"; return 0 }
  if (bests == 0) { last_why = "unknown-link"; return 0 }
  last_why = "ok " int(bestd + 0.5) "m"
  return bests
}
function clear_cand(   k) { for (k in cand) delete cand[k] }

# 채택 규칙
function valid(v) { return v >= 30 && v <= 110 && v % 10 == 0 }
function on_fix(t, v) {
  last_fix = t
  if (!valid(v)) {
    cand_v = 0
    if (cur > 0 && t - last_match > LOST) { dbg("drop " cur " (lost)"); cur = 0 }
    return
  }
  last_match = t
  if (v == cur) { cand_v = 0; return }
  if (v != cand_v) { cand_v = v; cand_t = t; return }
  # 낮아짐(채택 값보다 작음)은 같은 값 두 표본이면 바로, 높아짐(모름에서 처음 포함)은 HOLD초 (11-30)
  if ((cur > 0 && v < cur) || t - cand_t >= HOLD) { dbg("adopt " v " (was " cur ")"); cur = v; cand_v = 0 }
}
function value_now(t) {
  if (t - last_fix > STALE) return 0
  if (cur > 0 && t - last_match > LOST) return 0
  return cur
}

BEGIN {
  if (TILES == "") TILES = "/data/nemesis/dn8/tiles"
  if (DBGFILE == "") DBGFILE = "/dev/stderr"
  if (HOLD == "") HOLD = 3
  if (LOST == "") LOST = 5
  if (STALE == "") STALE = 3
  if (MINSPD == "") MINSPD = 1.5
  if (RADIUS == "") RADIUS = 20
  if (HDGTOL == "") HDGTOL = 45
  if (OVERLAP == "") OVERLAP = "limit"
  HOLD += 0; LOST += 0; STALE += 0; MINSPD += 0; RADIUS += 0; HDGTOL += 0
  live = (MARK == "") ? 1 : 0
  tix = -1; tiy = -1; nl = 0; cur = 0; cand_v = 0; last_fix = -1000; last_match = -1000; have_prev = 0; dayoff = 0; lastsec = -1
  over60 = 0; max60 = 0; stat_t = 0; nsec = 0; nmov = 0; nfill = 0; moving = 0
}

$2 ~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/ {
  now = tsec($2) + dayoff
  if (now < lastnow - 43200) { dayoff += 86400; now += 86400 }    # 자정 넘김
  lastnow = now
  if (!live) { if (index($0, MARK) > 0) { live = 1; dbg("mark seen") } ; next }

  if (index($0, "[POS_15]") > 0) {
    p = index($0, "("); q = index($0, ")")
    if (p > 0 && q > p) {
      split(substr($0, p + 1, q - p - 1), c, ",")
      lon = (c[1] + 0) / 360000; lat = (c[2] + 0) / 360000
      if (lon > 120 && lat > 30) {
        if (have_prev) {
          dx = (lon - plon) * 111320 * cos(lat * 3.14159265 / 180); dy = (lat - plat) * 110574
          dist = sqrt(dx * dx + dy * dy); dt = now - pt
          spd = (dt > 0) ? dist / dt : 0
          moving = (spd >= MINSPD)
          if (spd < MINSPD) {
            last_fix = now
            if (cur > 0) last_match = now               # 정차 중: 직전 값 유지
          } else {
            hd = bearing(dx, dy)
            ix = int(lon * 100); iy = int(lat * 100)
            if (ix != tix || iy != tiy) load_tile(ix, iy)
            v = match_pt(lon, lat, hd)
            if (v != lastv || last_why != lastwhy) { dbg("match " v " " last_why); lastv = v; lastwhy = last_why }
            on_fix(now, v)
          }
        } else last_fix = now
        plon = lon; plat = lat; pt = now; have_prev = 1
      }
    }
  }
  # 1초에 한 줄
  s = int(now)
  if (s != lastsec) {
    lastsec = s; v = value_now(now); print v; fflush()
    nsec++; mv = (moving && now - last_fix <= STALE); if (mv) nmov++; if (mv && v > 0) nfill++
    if (v > 60) { over60++; if (v > max60) max60 = v }
    if (STATFILE != "" && s - stat_t >= 60) {
      stat_t = s
      print "run " (MARK == "" ? "-" : MARK) " secs " nsec " moving " nmov " filled " nfill " over60 " over60 " max " max60 > STATFILE; close(STATFILE)
    }
  }
}
