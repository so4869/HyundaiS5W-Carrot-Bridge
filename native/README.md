# native

패키지 `bin/`에 들어가는 ARM 실행 파일의 원본.

| 원본 | 들어가는 곳 | 하는 일 |
|---|---|---|
| `udpsend.c` | `bin/udpsend` (0.3.0부터) | 브릿지 출력 줄을 당근으로 UDP 전송 |
| `wpactl.c` | `bin/wpactl` (0.4.0부터) | wpa_supplicant 제어 소켓에 명령 보내기(유닛에 wpa_cli가 없어서) |
| `commakick.c` | `bin/commakick` (0.2.7~0.2.8만) | 지금 패키지에는 안 들어감 |
| `fake_wpa.c` | – | `wpactl` 시험용 가짜 wpa_supplicant |

- 유닛용은 `arm-linux-gnueabi` 정적 링크(ELF 32-bit ARM EABI5, stripped). PC에서도 그대로 빌드돼 시험할 수 있다.
- 패키지에 실제로 들어가는 바이너리는 `package/PINS`의 md5로 고정한다. 여기서 다시 빌드해도 md5가 같다는 보장은 없으니, 다시 빌드했으면 `PINS`를 바꾸는 커밋으로 남긴다.
- 유닛용을 빌드한 명령은 기록에 남아 있지 않다. 다음에 빌드할 때 이 파일에 적는다.
