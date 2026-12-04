# dn8 bridge 자동 실행 서비스: 초안 v0 (2026-11-29)

## 0. 결정 사항
- 브리지 자동 실행 서비스는 **계속 유지**한다.
- 원격 셸은 **개발 중에만** 서비스에 넣는다.
  - 개발이 끝나면 서비스에서 원격 셸만 뺀다(파일 하나와 `[service.1]` 하나를 지움).
  - 그 뒤에 필요하면 USB 수동 실행으로 띄운다. 시간 제한은 없다(시동을 끄면 사라짐).

## 1. 패키지
- id: `dn8.bridge`
- name: `DN8 Bridge`
- short-desc: `순정내비→당근 브리지 (원격셸=개발용, 개발 완료 후 제거)`

| 섹션 | 파일 | mode | 하는 일 |
|---|---|---|---|
| `[service.0]` name=bridge | `svc/bridge.sh` | restart | 동글 → 핫스팟 → IP → 콤마 → 브리지 루프. 끝나지 않음 |
| `[service.1]` name=remote | `svc/remote.sh` | restart | **개발용.** wlan0 IP를 기다렸다가 tcpsvd 2323. 서비스 본체와 분리 |
| `[app.0]` kind=sh | `bin/remote_once.sh` | – | 같은 원격 셸을 손으로 한 번 띄움(개발 완료 뒤 USB 수동 실행판과 같은 코드) |

- 파일
  - `bin/bridge.awk`: v0.3
  - `bin/88x2bu.ko`: md5 확인
  - `lib/common.sh`: toast, up, loaded, bootid, 로그 함수
- 설정은 패키지 밖 `/data/nemesis/dn8/config`에 둔다. 업데이트해도 남게 하려고.

```
enabled=1          # 0이면 아무것도 안 함(드라이버도 안 올림), 60초마다 다시 읽음
remote=1           # 0이면 remote.sh가 tcpsvd를 안 띄우고 대기
school_cap=40
unknown_limit=0
comma_ip=auto      # auto 또는 고정 주소
debug=0
```

- 핫스팟 정보: 지금처럼 `/data/nemesis/wifi/wifi.conf`(SSD에서 복사), 설정과는 분리
- 상태 파일(브리지 → 원격 셸 전달): `/data/nemesis/dn8/state`. 한 줄: `ip=<wlan0 IP> comma=<주소> since=<uptime>`

## 2. bridge.sh 순서와 실패 처리 (검토 11개 항목 반영)
1. 안드로이드 부팅 완료(sys.boot_completed=1) 뒤 3초 대기 (11-30 결정, 예전 uptime 90초)
2. `enabled=0`이거나 순정 Wi-Fi(bcmdhd 올라옴 또는 wifi_on=1)면 → 60초마다 다시 보며 대기 (종료하지 않음, 5회 제한 보호)
3. **연속 실패 방지**: insmod 직전에 `insmod.trying`을 쓰고 sync
   - wlan0이 뜬 뒤 60초를 버티면 지운다.
   - 부팅했는데 그 파일이 남아 있으면 이번 부팅에는 드라이버를 올리지 않는다. 토스트로 알리고 대기.
4. usbfs 가드 → insmod (`rtw_country_code=KR ifname=wlan0 if2name=kpp%d`, 이미 올라와 있으면 건너뜀)
5. wlan0 대기. 동글이 없으면 2초마다 확인하며 계속 대기
6. 동글이 붙으면 순서대로:
   1. wpa_supplicant(conf 1000:1010 660, ctrl dir wifi, `-d` 없음)
   2. 3초 뒤 SIGHUP (15초 뒤에도 대기면 down/up)
   3. 붙으면 `udhcpc -f`(dhcp.sh 고정 경로)
   4. 10초 뒤 IPv6 끄기
7. 콤마 찾기
   - 설정 주소 → 저장 주소 → ARP 후보 순(`sleep 3 | nc` 판정)
   - 못 찾으면 30초마다 다시
8. 브리지 루프
   - 매번 새 MARK
   - 파이프: `logcat -s ExSL ClusterService SystemService dn8bridge | awk -v MARK -v SCHOOL_CAP -v UNKNOWN_LIMIT -f bridge.awk | nc 콤마 7712`
   - 보낸 줄은 저장하지 않고 개수만 센다(`tee` 대신 awk 안에서 셈 → 상태 파일).
   - nc가 끝나면 logcat·awk 정리 후 재시도. 간격은 5초에서 두 배씩 늘려 **최대 10초**, 30초 넘게 이어지면 5초로 되돌림.
   - 끝난 이유를 한 줄로: 콤마 닿음(ping)? 핫스팟 붙음(operstate)? wlan0 있음? → `comma-down` / `hotspot-down` / `dongle-gone` / `comma-refused`
9. 동글 빠짐(wlan0 사라짐 또는 ifindex 바뀜)
   - wpa·udhcpc·브리지 파이프를 정리하고 5번부터 다시
   - 가드와 드라이버는 그대로
10. 연결 중에는 검색하지 않음. 끊겼을 때만 60초 간격으로 HUP과 down/up
11. 로그는 상태가 바뀔 때만 한 줄씩(`/data/nemesis/logs/dn8.bridge/bridge.log`)
   - 1MB가 넘으면 `.1`로 돌림
   - 브리지 DEBUG는 기본 끔
   - 토스트는 상태 변화 때만(연결됨·끊김·콤마 찾음), 같은 토스트는 5분에 한 번까지

## 3. remote.sh (개발용, 분리)
- `remote=0`이거나 상태 파일에 ip가 없으면 10초마다 다시 보며 대기
- ip가 생기거나 바뀌면 tcpsvd를 `-E <wlan0 IP> 2323`으로 다시 띄운다(0.0.0.0 금지)
- 토큰: **고정 토큰**(2026-11-29 결정). SSD의 `remote.token`을 "예" 때 `/data/nemesis/wifi/remote.token`(600)으로 복사하고, 바꿀 때는 SSD에 새 파일을 넣는다. 기록·메시지에 남기지 않는다.
- 프로토콜: 지금과 같음(GET/PUT/SH/명령)

## 4. 지금 USB "예" 스크립트(NEMESIS.sh)와의 관계
- 서비스가 설치돼 있고 enabled=1이면, NEMESIS.sh는 동글·핫스팟·콤마 부분을 **건너뛴다.**
  - 판단: `/data/nemesis/apps/dn8.bridge` 존재 + config
  - 그때 NEMESIS.sh가 하는 일은 주행 기록과 wifi.conf·remote.token·config 복사만이다.
- 주행 기록 방식(SSD 직접 기록 등)은 보류 중이라 이번 초안 범위가 아니다.
- **포트 문제**: USB 포트가 하나라서, 동글을 꽂아 두면 기록용 SSD를 동시에 못 꽂는다. 허브(월요일)로 해결 예정.

## 5. 설치와 제거
- 설치: USB `type=install`로 `dn8.bridge.zip`
  - postinstall이 `/data/nemesis/dn8/config`가 없을 때만 기본값을 쓴다.
- preuninstall(일반적인 정리. 계획은 패키지 제거가 아니라 원격 셸 빼기임)
  - 우리 wpa·udhcpc·tcpsvd·브리지 파이프·logcat 종료
  - rmmod 시도(실패하면 "재부팅하면 사라짐" 토스트)
  - 가드 폴더 삭제
  - `/data/nemesis/dn8` 삭제
  - wifi.conf는 사용자 것이라 남김
- 원격 셸 빼기(개발 완료 때): `[service.1]`와 `svc/remote.sh`를 지운 새 판을 업데이트로 설치. 설정·브리지는 그대로

## 6. 열린 질문
1. ~~토큰~~ → **결정: 고정 토큰 (a)**. 원래 질문: 원격 셸 토큰을 부팅마다 새로 만들면, PC가 새 토큰을 받을 통로가 없다.** 재부팅 뒤에는 열린 세션이 없고 SSD도 안 꽂혀 있기 때문이다.
   - (a) 지금처럼 고정 토큰(SSD로 한 번 넣음, `remote.token`을 새로 넣으면 교체)
   - (b) 부팅마다 새로 만들고, SSD를 꽂아 "예"를 누를 때 SSD로 복사
   - (c) 부팅마다 새로 만들고 화면 토스트로 10초 표시
   - 의견: 개발 기간에만 쓰는 것이라 (a)가 실용적이다. 노출 범위는 wlan0 바인딩과 폰 핫스팟 WPA2로 제한된다.
2. 주행 중 원격 셸 접속 거부(차속 > 0): tcpsvd 앞단 rsh.sh에서 최근 차속을 보고 거부할 수 있다. 넣을지?
3. 브리지 재시도 간격 상한 60초: 당근의 8초 끊김 판정과 무관하게 이 값으로 충분한지?

## 7. 결정 (2026-11-29)
- 원격 셸: **주행 중에도 항상 접속 받음**
- 브리지 재접속 간격 상한: **10초** (5초 → 10초)
- SSD의 remote.token: **남겨둠** (복사 뒤 지우지 않음)
