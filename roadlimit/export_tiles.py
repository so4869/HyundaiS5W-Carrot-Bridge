"""공공 표준노드링크(서울·경기) -> 헤드유닛용 지도 칸(타일) 파일.
칸: 0.01도(약 900m x 1.1km). 경로 tiles/<ix>/<iy>.t, ix = int(경도*100), iy = int(위도*100).
칸마다 그 칸과 둘레 약 30m 안에 걸치는 링크 조각을 담는다(경계에서 이웃 칸을 안 읽어도 되게).
한 줄 = 링크 하나(의 칸 안 부분): "제한 표시 x1 y1 x2 y2 ..."
  제한: MAX_SPD(km/h). 10(주차장·단지 등 정책값)과 0은 0(모름)으로.
  표시: 1 = 겹친 구간 가능(ROAD_TYPE != 000, MULTI_LINK = 1, CONNECT = 1 중 하나), 0 = 아님
  x, y: 칸 원점(ix/100, iy/100)에서 1e-5도 단위 정수(약 1m). 링크 진행 방향(시작 노드→끝 노드) 순서.
사용: python3 -I export_tiles.py sg_links.pkl <출력폴더>
"""
import os, sys, pickle, collections

T = 0.01
M = 0.0003          # 칸 둘레 여유(도)
U = 1e5             # 좌표 단위(1e-5도)

def main():
    src, out = sys.argv[1], sys.argv[2]
    keep = pickle.load(open(src, 'rb'))
    tiles = collections.defaultdict(list)
    for r, ll in keep:
        spd = int(r['MAX_SPD'] or 0)
        if spd in (0, 10): spd = 0
        flag = 1 if (r['ROAD_TYPE'] != '000' or r['MULTI_LINK'] == '1' or r['CONNECT'] == '1') else 0
        # 이 링크가 걸치는 칸들: 칸마다 그 칸 둘레 안에 드는 조각들을 이어 붙인 점 열
        touched = set()
        for (x1, y1), (x2, y2) in zip(ll, ll[1:]):
            for ix in range(int((min(x1, x2) - M) / T), int((max(x1, x2) + M) / T) + 1):
                for iy in range(int((min(y1, y2) - M) / T), int((max(y1, y2) + M) / T) + 1):
                    touched.add((ix, iy))
        for ix, iy in touched:
            x0, y0 = ix * T, iy * T
            lo_x, hi_x, lo_y, hi_y = x0 - M, x0 + T + M, y0 - M, y0 + T + M
            run = []
            def flush():
                if len(run) >= 2:
                    tiles[(ix, iy)].append(f"{spd} {flag} " + " ".join(f"{round((x - x0) * U)} {round((y - y0) * U)}" for x, y in run))
            for (x1, y1), (x2, y2) in zip(ll, ll[1:]):
                inside = not (max(x1, x2) < lo_x or min(x1, x2) > hi_x or max(y1, y2) < lo_y or min(y1, y2) > hi_y)
                if inside:
                    if not run: run.append((x1, y1))
                    run.append((x2, y2))
                else:
                    flush(); run = []
            flush()
    n = 0; size = 0
    for (ix, iy), lines in tiles.items():
        d = os.path.join(out, str(ix)); os.makedirs(d, exist_ok=True)
        p = os.path.join(d, f"{iy}.t")
        with open(p, 'w') as f:
            f.write("\n".join(lines) + "\n")
        n += 1; size += os.path.getsize(p)
    print(f"{n} tiles, {size/1e6:.1f} MB -> {out}")

if __name__ == '__main__':
    main()
