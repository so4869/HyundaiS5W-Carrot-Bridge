# HyundaiS5W-Carrot-Bridge: 설치용 zip 만들기와 시험.  내 환경 값은 local.mk(깃에 안 들어감)에 둔다. local.mk.example 참고.
-include local.mk
PY ?= python3 -I

.PHONY: package verify prebuilt test
# 설치용 zip: build/dn8.bridge-<판>.zip. 같은 커밋이면 zip의 md5도 같다.
package:
	$(PY) tools/mkpkg.py build

# 만든 것과 예전 zip을 파일마다(md5, 실행 권한) 견준다:  make verify ZIP=../old/dn8.bridge-0.4.0-r9e.zip
verify:
	$(PY) tools/mkpkg.py build --compare $(ZIP)

# 밖에서 만든 바이너리를 prebuilt/<md5>로 들여온다:  make prebuilt SRC="<zip 또는 폴더> ..."
prebuilt:
	$(PY) tools/mkpkg.py import $(SRC)

# 재생 시험: 합성 입력은 항상, 실제 주행 입력은 DN8_REPLAY_IN, DN8_TILES가 있을 때
test:
	DN8_REPLAY_IN="$(DN8_REPLAY_IN)" DN8_TILES="$(DN8_TILES)" DN8_AWK="$(DN8_AWK)" $(PY) tests/replay/run.py
