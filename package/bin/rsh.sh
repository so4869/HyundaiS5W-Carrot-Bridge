#!/system/bin/sh
# tcpsvd가 접속마다 실행. 첫 줄 토큰, 둘째 줄 할 일: GET <경로> | PUT <경로> | SH | <셸 명령>
export PATH=/sbin:/vendor/bin:/system/sbin:/system/bin:/system/xbin
read t
[ "$t" = "$(cat /data/nemesis/wifi/remote.token)" ] || { echo "denied"; exit 1; }
read c
case "$c" in
  "GET "*) exec cat "${c#GET }" ;;
  "PUT "*) exec cat > "${c#PUT }" ;;
  SH) exec /system/bin/sh -i 2>&1 ;;
  *) exec /system/bin/sh -c "$c" 2>&1 ;;
esac
