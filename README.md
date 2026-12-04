# dn8-bridge

DN8 HEV Gen5W 헤드유닛(NEMESIS)에서 순정 내비의 카메라·방지턱·제한속도를 읽어 콤마(당근, carrotpilot)로 보내는 `dn8.bridge` 패키지.

## 폴더

| 폴더 | 내용 |
|---|---|
| `bridge/bridge.awk` | 순정 내비 logcat 줄 → 당근용 JSON 한 줄. 파일 하나이고 판은 커밋·태그로 남긴다 |
| `package/` | NEMESIS 패키지 원본(`NEMESIS.data`, `svc/`, `scripts/`, `lib/`, `bin/*.sh`) |
| `package/PINS` | zip에 넣을, 이 폴더 밖 파일의 md5(브릿지 판, 드라이버 `.ko`, 정적 ARM 실행 파일) |
| `native/` | 패키지에 들어가는 ARM 실행 파일의 C 원본 |
| `roadlimit/` | 공공 표준노드링크 → 헤드유닛용 지도 칸을 만드는 스크립트 |
| `tests/replay/` | 저장된 logcat을 브릿지에 통과시켜 출력 md5를 기대값과 견주는 시험 |
| `tools/` | PC에서 쓰는 도구(`hu.py` 원격 셸 등)와 패키지 빌드(`mkpkg.py`) |
| `docs/` | 서비스 설계 |

## 판과 태그

브릿지와 패키지는 판이 따로 간다.

- `bridge-v0.6.6r6`: `bridge/bridge.awk`의 판. 태그 메시지에 md5가 있다.
- `pkg-0.4.0-r9e`: 설치용 zip의 판. 태그 메시지에 원래 zip의 md5가 있다.
- `withdrawn/…`: 철회한 판. 주 가지에는 없다.

패키지가 어느 브릿지 판을 싣는지는 `package/PINS`의 `bin/bridge.awk` 줄이 정한다. 그래서 브릿지 후보가 주 가지에 먼저 올라가 있어도 설치용 zip은 바뀌지 않는다. 차에 새 브릿지를 올리는 것은 그 한 줄을 바꾸는 커밋이다.

## 만들기

```
make prebuilt SRC="<바이너리가 든 zip 또는 폴더>"   # 처음 한 번: .ko와 실행 파일을 prebuilt/<md5>로
make package                                       # build/dn8.bridge-<판>.zip
make verify ZIP=<예전 zip>                          # 파일마다 md5·권한 견주기
```

- md5가 `PINS`와 다르면 만들지 않는다.
- 같은 커밋에서 만든 zip은 md5가 같다. 태그와 zip md5가 맞으면 같은 파일이다.

## 시험

```
make test
```

- 합성 입력(`tests/replay/synth/`)은 항상 돈다.
- 실제 주행 입력은 위치가 들어 있어 레포에 없다. `local.mk`에 폴더를 적으면 그것도 돈다(`local.mk.example` 참고).
- 기대값은 `tests/replay/expected.tsv`(입력 이름과 출력 md5).

## 레포에 넣지 않는 것

- 주행 기록, 재생 입력(`.in`), 지도 원본·칸 파일, 분석 결과: 위치가 들어 있거나 크다.
- `.ko`와 실행 파일: md5만 `PINS`에 남긴다. 커널 모듈 원본은 따로 둔다.
- 주소·토큰: `tools/local.conf`, `local.mk`.
- NEMESIS 배포물과 문서.

## 이력에 대해

2026-12-04에 작업 폴더의 판별 파일(`bridge_v0.awk` … `bridge_v066.awk`, `dn8.bridge-0.2.5.zip` … `0.4.0-r9e.zip`)을 차례로 커밋해 옮겼다. 커밋의 작성 시각은 그 파일의 시각이다.
