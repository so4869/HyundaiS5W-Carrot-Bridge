#!/usr/bin/env python3
"""재생 시험: 저장된 logcat을 bridge/bridge.awk에 통과시켜 출력 md5를 expected.tsv와 견준다.
  python3 -I tests/replay/run.py [--update] [-v 이름=값 ...]      (보통은 make test)

입력
  - tests/replay/synth/*.in        합성 입력(위치 없음). 항상 돈다.
  - DN8_REPLAY_IN의 폴더들의 *.in   실제 주행 logcat(위치가 있어 레포에 없음). DN8_TILES(지도 칸 폴더)가 있어야 돈다.
awk 인자는 차의 svc/bridge.sh와 같다(MARK, STATFILE, 디버그는 출력에 영향이 없어 뺌).
DN8_AWK로 awk 명령을 바꿀 수 있다(예: 컨테이너의 busybox awk). PC awk와 유닛 busybox awk의 출력은 같아야 한다.
--update: 이번에 돈 입력의 기대값을 지금 출력으로 바꾼다(브릿지를 일부러 고쳤을 때만).
"""
import glob, hashlib, os, shlex, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__)); TOP = os.path.dirname(os.path.dirname(HERE))
AWKF = os.path.join(TOP, 'bridge', 'bridge.awk'); EXP = os.path.join(HERE, 'expected.tsv')
CAR = ['WRAP=0', 'SCHOOL_CAP=40', 'UNKNOWN_LIMIT=0', 'FILL=1', 'FILL_MAX=60', 'CONFLICT=chain']
def main():
    a = sys.argv[1:]; update = '--update' in a
    extra = [x for i, x in enumerate(a) if i and a[i - 1] == '-v']
    awk = shlex.split(os.environ.get('DN8_AWK') or 'awk')
    tiles = os.environ.get('DN8_TILES') or ''
    ins = [(p, '/nonexistent') for p in sorted(glob.glob(os.path.join(HERE, 'synth', '*.in')))]
    real = [p for d in (os.environ.get('DN8_REPLAY_IN') or '').split() for p in sorted(glob.glob(os.path.join(d, '*.in')))]
    if real and not os.path.isdir(tiles): print(f'실제 입력 {len(real)}개는 건너뜀: DN8_TILES 폴더가 없음'); real = []
    ins += [(p, tiles) for p in real]
    exp = {}
    if os.path.exists(EXP):
        for l in open(EXP, encoding='utf-8'):
            l = l.split('#')[0].split()
            if len(l) == 2: exp[l[0]] = l[1]
    head = open(AWKF, encoding='utf-8').readline().strip()[:40]
    print(f'{head}  md5 {hashlib.md5(open(AWKF, "rb").read()).hexdigest()}  awk: {" ".join(awk)}')
    bad = 0; seen = set()
    for p, t in ins:
        name = os.path.basename(p)[:-3]
        if name in seen: print(f'  이름 겹침 {name}: 건너뜀'); bad += 1; continue
        seen.add(name)
        args = awk + [x for v in CAR + ['TILES=' + t] + extra for x in ('-v', v)] + ['-f', AWKF]
        with open(p, 'rb') as f: r = subprocess.run(args, stdin=f, capture_output=True)
        if r.returncode: print(f'  awk 실패 {name}: {r.stderr.decode()[:200]}'); bad += 1; continue
        m = hashlib.md5(r.stdout).hexdigest(); n = r.stdout.count(b'\n')
        if update: exp[name] = m; print(f'  기록 {name} {m} ({n}줄)')
        elif name not in exp: print(f'  기대값 없음 {name} {m} ({n}줄)'); bad += 1
        elif exp[name] != m: print(f'  다름 {name}: 기대 {exp[name]} / 지금 {m} ({n}줄)'); bad += 1
        else: print(f'  같음 {name} ({n}줄)')
    if update:
        with open(EXP, 'w', encoding='utf-8') as f:
            f.write('# <입력 이름> <bridge.awk 출력 md5>   차와 같은 인자, 주 가지의 bridge/bridge.awk 기준 (run.py --update로 고침)\n')
            f.write('# 실제 주행 입력의 값은 지도 칸 판에 따라 달라진다(위치 줄이 있는 입력). 기준: tiles_qt32_lanes, 원본 2026-11-11판\n')
            for k in sorted(exp): f.write(f'{k} {exp[k]}\n')
    print(f'입력 {len(seen)}개: ' + ('모두 기대값과 같음' if not bad and not update else '기대값을 고쳐 씀' if update else f'어긋난 것 {bad}개'))
    return 1 if bad else 0
if __name__ == '__main__': sys.exit(main())
