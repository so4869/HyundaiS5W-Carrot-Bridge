#!/usr/bin/env python3
"""drivelog 묶음을 PC에서 이어 붙인다.

두 형식:
  - 0.3.3 split(logcat-aaaa, logcat-aaab …): logcat 하나를 크기로만 나눈 것이라 겹침이 없다. 이름순으로 그냥 잇는다.
  - 0.3.2 표시(logcat-NNNN.txt): 묶음마다 링 버퍼를 다시 쏟은 겹침이 있어 끝 표시 "chunk <N> end"로 자른다.
    · 묶음 N은 이전 묶음의 끝 표시 줄 다음부터, 자기 끝 표시 줄까지만 쓴다.
    · 끝 표시가 없으면(시동 꺼짐, 멈춤) 그 묶음은 끝까지 쓴다. 이전 끝 표시를 못 찾으면 묶음 전체를 쓰고 경고한다.
쓰기:
  dl_join.py <세션 폴더> [출력 파일]          (출력 기본값: <세션 폴더>/joined.txt)
  dl_join.py --all <dn8log 폴더> <출력 폴더>  (세션마다 하나씩, 0.3.3 일련번호 순서. 번호 없는 예전 세션은 이름순으로 앞에)
"""
import re
import sys
from pathlib import Path

SPLIT_RE = re.compile(r"^logcat-[a-z]{4}$")
MARK_RE = re.compile(r"^logcat-(\d{4})\.txt$")


def join_split(files, w):
    total = 0
    for f in files:
        data = f.read_bytes()
        w.write(data)
        n = data.count(b"\n")
        total += n
        print(f"{f.name}: {len(data)} bytes, {n} lines")
    return total


def join_marked(files, w):
    prev = None
    total = 0
    for f in files:
        n = MARK_RE.match(f.name).group(1)
        mine = f"chunk {n} end"
        lines = f.read_bytes().splitlines(keepends=True)
        start = 0
        if prev is not None:
            want = f"chunk {prev} end".encode()
            idx = next((i for i, l in enumerate(lines) if want in l), None)
            if idx is None:
                print(f"warning: {f.name}: '{want.decode()}' not found, keeping the whole chunk (possible duplicates)")
            else:
                start = idx + 1
        end = len(lines)
        idx = next((i for i in range(start, len(lines)) if mine.encode() in lines[i]), None)
        if idx is not None:
            end = idx + 1
        elif f != files[-1]:
            print(f"warning: {f.name}: own end mark not found, keeping to the end (possible duplicates)")
        w.writelines(lines[start:end])
        total += end - start
        print(f"{f.name}: lines {start + 1}..{end} of {len(lines)}")
        prev = n
    return total


def join_session(ses: Path, out: Path):
    split = sorted(f for f in ses.iterdir() if SPLIT_RE.match(f.name))
    marked = sorted(f for f in ses.iterdir() if MARK_RE.match(f.name))
    if not split and not marked:
        print(f"skip {ses}: no logcat files")
        return
    with out.open("wb") as w:
        total = join_split(split, w) if split else join_marked(marked, w)
    print(f"wrote {out} ({total} lines, {'split' if split else 'marked'})")


def ses_key(p: Path):
    m = re.match(r"^(\d{6})-", p.name)
    return (1, int(m.group(1)), p.name) if m else (0, 0, p.name)


def main():
    if len(sys.argv) >= 2 and sys.argv[1] == "--all":
        root, outdir = Path(sys.argv[2]), Path(sys.argv[3])
        outdir.mkdir(parents=True, exist_ok=True)
        for ses in sorted((d for d in root.iterdir() if d.is_dir()), key=ses_key):
            join_session(ses, outdir / f"{ses.name}.txt")
        return
    ses = Path(sys.argv[1])
    out = Path(sys.argv[2]) if len(sys.argv) > 2 else ses / "joined.txt"
    join_session(ses, out)


if __name__ == "__main__":
    main()
