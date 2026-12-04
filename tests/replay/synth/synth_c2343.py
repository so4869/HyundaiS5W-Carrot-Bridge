#!/usr/bin/env python3
# 23:43:18 사례 재구성(차 기록기 손실 구간이라 원본 logcat이 없음): 차 bridge_dbg의 사건 시각 + 차속 35 km/h 가정.
# 방지턱 63 m(18.67) -> 보호구역 13이 덮음(22.33) -> 카메라 7 제한 30 210 m(25.64) -> 구역 끝(59.76). 0.6초 주기.
T0 = 23*3600+43*60+10.0
def ts(t): return '12-03 %02d:%02d:%06.3f' % (t//3600, t%3600//60, t%60)
L = []
def safe(t, ty, st, d): L.append((t, f"{ts(t)}  1769  2807 I ExSL    : [2807][mVoid CGuidanceData::updateAle:  723] [GUIDE] updateAlertMainSafeInfo : _type[{ty}] safeType[{st}] remainDist[{d}]"))
def cam(t, ty, ct, sl, d):
    L.append((t+0.001, f"{ts(t+0.001)}  1769  2807 I ExSL    : [2807][mBool CGuidanceData::updateAle:  709] [GUIDE] updateAlertMainCameraInfo : type[{ty}] cameraType[{ct}] speedLimit[{sl}] remainDist[{d}]"))
    L.append((t+0.002, f"{ts(t+0.002)}  1769  2807 I ExSL    : [2807][mVoid CGuidanceData::updateAle:  783] [GUIDE] updateAlertSubCameraInfo : type[10] cameraType[0] speedLimit[0] remainDist[0]"))
L.append((T0-1, f"{ts(T0-1)}  1001  1067 V SystemService: Vehicle Speed Changed to : 35"))
v = 35/3.6; t = T0; b0 = 23*3600+43*60+18.67; z0 = 23*3600+43*60+22.33; z1 = 23*3600+43*60+59.76; tc = 23*3600+43*60+25.64
while t < T0 + 52:
    if t < b0: safe(t, 2, 0, 0)
    elif t < z0: safe(t, 0, 1, max(0, int(63 - v*(t-b0))))
    elif t < z1: safe(t, 0, 13, 0)
    else: safe(t, 2, 0, 0)
    if tc <= t < tc + 210/v: cam(t, 0, 7, 30, int(210 - v*(t-tc)))
    else: cam(t, 10, 0, 0, 0)
    t += 0.6
open(__import__('os').path.join(__import__('os').path.dirname(__import__('os').path.abspath(__file__)), 'c2343.in'), 'w').write('\n'.join(l for _, l in sorted(L)) + '\n')
