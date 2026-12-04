#!/usr/bin/env python3
# r2 시험: 방지턱(순정 1, 140 m)이 카메라 50(400 m)보다 낮아 주 항목이 된 뒤, 카메라가 30 제한 60 m로 바뀜 -> 카메라로 넘어가야 함.
T0 = 12*3600
def ts(t): return '12-04 %02d:%02d:%06.3f' % (t//3600, t%3600//60, t%60)
L = []
def safe(t, ty, st, d): L.append((t, f"{ts(t)}  1769  2807 I ExSL    : [2807][mVoid CGuidanceData::updateAle:  723] [GUIDE] updateAlertMainSafeInfo : _type[{ty}] safeType[{st}] remainDist[{d}]"))
def cam(t, ty, ct, sl, d):
    L.append((t+0.001, f"{ts(t+0.001)}  1769  2807 I ExSL    : [2807][mBool CGuidanceData::updateAle:  709] [GUIDE] updateAlertMainCameraInfo : type[{ty}] cameraType[{ct}] speedLimit[{sl}] remainDist[{d}]"))
    L.append((t+0.002, f"{ts(t+0.002)}  1769  2807 I ExSL    : [2807][mVoid CGuidanceData::updateAle:  783] [GUIDE] updateAlertSubCameraInfo : type[10] cameraType[0] speedLimit[0] remainDist[0]"))
L.append((T0-1, f"{ts(T0-1)}  1001  1067 V SystemService: Vehicle Speed Changed to : 40"))
v = 40/3.6; t = T0
while t < T0 + 14:
    e = t - T0
    safe(t, 0, 1, max(0, int(140 - v*e)))
    if e < 4: cam(t, 0, 100, 50, int(400 - v*e))
    else: cam(t, 0, 100, 30, int(60 + 40 - v*(e-4)*1.0))
    t += 0.6
open(__import__('os').path.join(__import__('os').path.dirname(__import__('os').path.abspath(__file__)), 'camlate.in'), 'w').write('\n'.join(l for _, l in sorted(L)) + '\n')
