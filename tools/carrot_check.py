#!/usr/bin/env python3
"""당근 설정값이 브리지 인자(v0.6.5 기본값 또는 넘긴 값)와 같은지 본다. 읽기만 한다.
쓰기: python3 -I tools/carrot_check.py [브리지 awk 경로] [이름=값 ...]
  - 당근 웹서버의 읽기 전용 GET /api/params_bulk 를 HU 포워드(<헤드유닛 주소>:7000, tools/local.conf의 HU)로 부른다(핫스팟에 붙어 있어야 함).
  - 브리지 기본값은 awk 파일의 BEGIN 'if (X == "") X = 값' 줄에서 읽는다. 차에서 -v로 다른 값을 주면 이름=값으로 넘긴다.
  - params_bulk는 없는 이름이면 기본값을 돌려주므로, 판이 바뀌어 이름이 없어져도 "같음"으로 보일 수 있다.
"""
import json, re, sys, urllib.request
import os
TOP = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
def conf():
    d = {}; p = os.path.join(TOP, 'tools', 'local.conf')
    if os.path.exists(p):
        for l in open(p, encoding='utf-8'):
            if '=' in l and not l.startswith('#'): k, v = l.split('=', 1); d[k.strip()] = v.strip()
    return d
HU = os.environ.get('HU') or conf().get('HU')
if not HU: sys.exit('tools/local.conf에 HU=<헤드유닛 주소>를 적으세요')
HOST = f'http://{HU}:7000'
# 브리지 인자 -> (당근 설정 이름, 당근 값 -> 브리지 단위)
MAP = {
    'CR_SF': ('AutoNaviSpeedSafetyFactor', lambda v: v),
    'CR_DECEL': ('AutoNaviSpeedDecelRate', lambda v: v),
    'CR_END': ('AutoNaviSpeedCtrlEnd', lambda v: v),
    'BUMP_SPEED': ('AutoNaviSpeedBumpSpeed', lambda v: v),
    'BUMP_TIME': ('AutoNaviSpeedBumpTime', lambda v: v),
    'BUMP_END': ('AutoNaviSpeedBumpEndDistance', lambda v: v / 100),
}
# 브리지 동작의 전제(값이 다르면 브리지 값이 당근에서 다르게 쓰임)
EXPECT = {
    'AutoNaviSpeedCtrlMode': (lambda v: v >= 2, '2 이상이어야 방지턱 감속을 쓴다(0이면 브리지 카메라·보호구역·방지턱 전부 무시)'),
    'AutoRoadSpeedLimitOffset': (lambda v: v < 0, '음수면 도로 제한속도는 속도에 안 쓰인다(0 이상이면 채움 값이 속도 상한이 됨)'),
    'AutoSpeedUptoRoadSpeedLimit': (lambda v: v == 0, '0이 아니면 도로 제한속도가 속도에 쓰인다'),
    'ApplyModelSpeed': (lambda v: v == 0, '0이 아니면 nRoadLimitSpeed x 1.1이 쓰인다'),
}
def main():
    awk = os.path.join(TOP, 'bridge', 'bridge.awk')
    over = {}
    for a in sys.argv[1:]:
        if '=' in a: k, v = a.split('=', 1); over[k] = float(v)
        else: awk = a
    src = open(awk, encoding='utf-8').read()
    br = {}
    for k in MAP:
        m = re.search(r'if \(%s == ""\) %s = ([0-9.]+)' % (k, k), src)
        if m: br[k] = float(m.group(1))
    br.update(over)
    if not br:
        print(f'{awk}: v0.6.5 인자가 없는 판입니다(점검할 것 없음)'); return 0
    names = [MAP[k][0] for k in MAP] + list(EXPECT) + ['GitBranch', 'GitCommit']
    with urllib.request.urlopen(f'{HOST}/api/params_bulk?names=' + ','.join(names), timeout=8) as r:
        vals = json.load(r)['values']
    print(f"당근 {vals.get('GitBranch')} {str(vals.get('GitCommit'))[:7]}")
    bad = 0
    for k, (n, f) in MAP.items():
        cv = f(float(vals.get(n, 0))); bv = br.get(k)
        ok = bv is not None and abs(cv - bv) < 1e-6
        bad += not ok
        print(f"  {'같음' if ok else '다름'}  {k}={bv}  당근 {n}={vals.get(n)}")
    for n, (f, why) in EXPECT.items():
        ok = f(float(vals.get(n, 0) or 0)); bad += not ok
        print(f"  {'맞음' if ok else '주의'}  {n}={vals.get(n)}" + ('' if ok else f'  ({why})'))
    print('다른 값 없음' if not bad else f'다르거나 주의할 값 {bad}개')
    return 1 if bad else 0
if __name__ == '__main__':
    sys.exit(main())
