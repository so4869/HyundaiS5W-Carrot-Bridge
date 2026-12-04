#!/usr/bin/env python3
"""dn8.bridge 설치용 zip 만들기.  (레포 맨 위에서)  python3 -I tools/mkpkg.py <명령>

  build [--compare <예전 zip>]   build/dn8.bridge-<판>.zip 을 만든다. --compare면 예전 zip과 파일마다 견준다.
  import <zip 또는 폴더> ...      그 안의 바이너리(ELF: .ko, 정적 실행 파일)를 prebuilt/<md5>로 들여온다.

zip에 들어가는 것
  - package/ 아래 전부(PINS 빼고). 실행 권한은 깃에 적힌 대로.
  - package/PINS에 적힌, 이 폴더 밖 파일. 한 줄 = "<zip 안 경로> <md5> <권한 644|755> <출처>"
      출처 git:<태그>   그 태그의 bridge/bridge.awk (브릿지 판을 패키지와 따로 고정한다)
      출처 prebuilt     prebuilt/<md5> (밖에서 만든 바이너리. 깃에는 md5만 남는다)
    md5가 다르면 만들지 않는다.
같은 커밋에서 만들면 zip의 md5가 같다(파일 시각 = 그 커밋 시각, 이름순, zip -X, TZ=UTC).
"""
import hashlib, os, shutil, stat, subprocess, sys, zipfile
TOP = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PKG = os.path.join(TOP, 'package'); PRE = os.path.join(TOP, 'prebuilt'); OUT = os.path.join(TOP, 'build')
def md5b(b): return hashlib.md5(b).hexdigest()
def md5f(p): return md5b(open(p, 'rb').read())
def git(*a):
    return subprocess.run(['git', '-C', TOP] + list(a), capture_output=True, check=True).stdout
def die(m): print('mkpkg: ' + m, file=sys.stderr); sys.exit(1)

def pins():
    out = []
    p = os.path.join(PKG, 'PINS')
    if not os.path.exists(p): return out
    for l in open(p, encoding='utf-8'):
        l = l.split('#')[0].split()
        if not l: continue
        if len(l) != 4 or l[2] not in ('644', '755'): die('PINS 줄이 이상함: ' + ' '.join(l))
        out.append(l)
    return out

def version():
    v = ''
    for l in open(os.path.join(PKG, 'NEMESIS.data'), encoding='utf-8'):
        if l.startswith('package-version='): v = l.split('=', 1)[1].strip()
    try: d = git('describe', '--tags', '--match', 'pkg-*').decode().strip()[4:]
    except subprocess.CalledProcessError: d = v + '-untagged'
    dirty = bool(git('status', '--porcelain', '--', 'package', 'bridge').strip())
    return v, d + ('-dirty' if dirty else '')

def build(compare=None):
    ver, name = version()
    stage = os.path.join(OUT, 'stage', 'dn8.bridge')
    shutil.rmtree(os.path.join(OUT, 'stage'), ignore_errors=True); os.makedirs(stage)
    files = {}
    for d, _, fs in os.walk(PKG):
        for f in fs:
            src = os.path.join(d, f); rel = os.path.relpath(src, PKG)
            if rel == 'PINS' or f == '.DS_Store': continue
            files[rel] = (open(src, 'rb').read(), 0o755 if os.stat(src).st_mode & stat.S_IXUSR else 0o644)
    for rel, want, mode, src in pins():
        if rel in files: die(rel + ': package/에도 있고 PINS에도 있음')
        if src.startswith('git:'):
            try: b = git('show', src[4:] + ':bridge/bridge.awk')
            except subprocess.CalledProcessError: die(f'{rel}: 태그 {src[4:]}가 없음')
        elif src == 'prebuilt':
            p = os.path.join(PRE, want)
            if not os.path.exists(p): die(f'{rel}: prebuilt/{want} 없음 (make prebuilt SRC=... 로 들여올 것)')
            b = open(p, 'rb').read()
        else: die(f'{rel}: 모르는 출처 {src}')
        if md5b(b) != want: die(f'{rel}: md5가 PINS와 다름 ({md5b(b)} != {want})')
        files[rel] = (b, int(mode, 8))
    t = int(git('log', '-1', '--format=%ct').decode())
    names = set()
    for rel, (b, mode) in files.items():
        p = os.path.join(stage, rel); os.makedirs(os.path.dirname(p), exist_ok=True)
        open(p, 'wb').write(b); os.chmod(p, mode); os.utime(p, (t, t))
        names.add(rel)
        while '/' in rel:
            rel = rel.rsplit('/', 1)[0]; names.add(rel + '/')
    for n in names:
        if n.endswith('/'): os.chmod(os.path.join(stage, n), 0o755); os.utime(os.path.join(stage, n), (t, t))
    z = os.path.join(OUT, f'dn8.bridge-{name}.zip')
    if os.path.exists(z): os.remove(z)
    r = subprocess.run(['zip', '-X', '-q', z, '-@'], cwd=stage, input='\n'.join(sorted(names)).encode(),
                       env=dict(os.environ, TZ='UTC'))
    if r.returncode: die('zip 실패')
    print(f'{os.path.relpath(z, TOP)}  md5 {md5f(z)}  package-version {ver}  파일 {len(files)}개')
    for rel in sorted(files): print(f'  {md5b(files[rel][0])} {files[rel][1]:o} {rel}')
    if compare: sys.exit(cmp_zip(z, compare))

def zlist(p):
    d = {}
    with zipfile.ZipFile(p) as z:
        for i in z.infolist():
            if i.is_dir(): continue
            d[i.filename] = (md5b(z.read(i)), (i.external_attr >> 16) & 0o777)
    return d

def cmp_zip(new, old):
    a, b = zlist(new), zlist(old); bad = 0
    for n in sorted(set(a) | set(b)):
        if n not in a: print(f'  예전 zip에만 있음: {n}'); bad += 1
        elif n not in b: print(f'  새 zip에만 있음: {n}'); bad += 1
        elif a[n] != b[n]: print(f'  다름: {n}  새 {a[n][0][:8]} {a[n][1]:o} / 예전 {b[n][0][:8]} {b[n][1]:o}'); bad += 1
    print(f'{os.path.basename(old)} 와 견줌: ' + ('파일 %d개 모두 같음(md5, 권한)' % len(a) if not bad else f'다른 것 {bad}개'))
    return 1 if bad else 0

def imp(srcs):
    os.makedirs(PRE, exist_ok=True); n = 0
    def take(name, b, where):
        nonlocal n
        if b[:4] != b'\x7fELF': return
        m = md5b(b); p = os.path.join(PRE, m)
        if not os.path.exists(p):
            open(p, 'wb').write(b); n += 1
            with open(os.path.join(PRE, 'INDEX'), 'a', encoding='utf-8') as f: f.write(f'{m} {os.path.basename(name)} {where}\n')
    for s in srcs:
        if os.path.isdir(s):
            for d, _, fs in os.walk(s):
                for f in fs: take(f, open(os.path.join(d, f), 'rb').read(), os.path.basename(s.rstrip('/')))
        else:
            with zipfile.ZipFile(s) as z:
                for i in z.infolist():
                    if not i.is_dir(): take(i.filename, z.read(i), os.path.basename(s))
    print(f'prebuilt: 새로 들여온 것 {n}개')

if __name__ == '__main__':
    a = sys.argv[1:]
    if a[:1] == ['build']: build(a[2] if a[1:2] == ['--compare'] and len(a) > 2 else None)
    elif a[:1] == ['import'] and len(a) > 1: imp(a[1:])
    else: print(__doc__); sys.exit(2)
