#!/bin/bash
# 사용: bash tests/tls_endpoints_test.sh [스크립트]. 실제 adb·dns-sd 는 부르지 않는다.
# ① tls_endpoints: adb 탐색에 이 폰이 없을 때 dns-sd 로 주소:포트를 찾는지(호출 인자·대역 필터·정리 포함)
# ② ensure_device: 그 결과로 알려진 IP 우선·시리얼 확인·불일치 시 연결 해제가 배선돼 있는지
# 가짜 dns-sd 는 실물처럼 스스로 끝나지 않는다 — dnssd_run 이 죽이지 않으면 케이스가 느려져 FAIL 한다.
SRC="${1:-$(cd "$(dirname "$0")/.." && pwd)/scripts/t33a-auto-tcpip.sh}"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fn=$(sed -n '/^tls_endpoints() {/,/^}/p' "$SRC"); run=$(sed -n '/^dnssd_run() (/,/^)/p' "$SRC")
ens=$(sed -n '/^ensure_device() {/,/^}/p' "$SRC"); sof=$(sed -n '/^serial_of() {/,/^}/p' "$SRC")   # serial_of 없는 이전 판도 허용
lan=$(sed -n '/^is_lan_ip() {/,/^}/p' "$SRC")
rim=$(sed -n '/^remember_lan_ip() (/,/^)/p' "$SRC")
idn=$(sed -n '/^identity_ok() {/,/^}/p' "$SRC")
[ -n "$fn" ] && [ -n "$run" ] && [ -n "$ens" ] || { echo "ABORT: tls_endpoints/dnssd_run/ensure_device 추출 실패 ($SRC)"; exit 2; }
fails=0

# 가짜 adb: mdns 목록·connect 성공 대상·시리얼을 파일에서 읽고, 모든 호출을 기록한다
cat > "$T/fakeadb" <<EOF
#!/bin/bash
echo "\$*" >> "$T/adb_calls"
case "\$1" in
  mdns) cat "$T/adb_out" ;;
  devices) echo "List of devices attached"; cat "$T/devices_out" 2>/dev/null ;;
  connect) if grep -qxF "\$2" "$T/already" 2>/dev/null; then echo "already connected to \$2"
           else grep -qxF "\$2" "$T/connect_ok" 2>/dev/null && echo "connected to \$2" || echo "failed to connect to \$2"; fi ;;
  # 시리얼 응답이 비면 serial_of 의 재시도 sleep 이 가짜 sleep 대기(5초)에 걸리지 않게 done 표시를 남긴다
  -s) [ "\$3 \$4 \$5" = "shell getprop ro.serialno" ] && { cat "$T/serial_of"; [ -s "$T/serial_of" ] || : > "$T/done"; } ;;
esac
EOF
# 가짜 dns-sd: 인자를 기록하고 준비된 출력을 낸 뒤 끝나지 않는다(exec 라 PID 가 그대로 — kill 대상)
cat > "$T/fakednssd" <<EOF
#!/bin/bash
echo "\$*" >> "$T/calls"; echo \$\$ >> "$T/pids"
case "\$1" in -B) cat "$T/b_out" ;; -L) cat "$T/l_out" ;; -G) cat "$T/g_out" ;; esac
: > "$T/done"
exec sleep 20
EOF
chmod +x "$T/fakeadb" "$T/fakednssd"

B_HDR='Timestamp     A/R    Flags  if Domain               Service Type         Instance Name'
b_line() { echo " 9:08:52.801  ${2:-Add}        2  11 local.               _adb-tls-connect._tcp. $1"; }
L_OK=' 9:14:52.401  adb-SER1-wFZOh4._adb-tls-connect._tcp.local. can be reached at Android_X.local.:38937 (interface 11)'
G_HDR='Timestamp     A/R  Flags         IF  Hostname                               Address                                      TTL'
g_line() { echo " 9:15:42.013  ${2:-Add}  40000002      11  Android_X.local.                $1                                 120"; }

# 셸 머리말: 가짜 주입 + sleep 은 "가짜 dns-sd 가 출력을 끝냈다"는 표시까지만 기다린다(부하 높을 때 뜨기 전 kill 방지)
PRE="ADB='$T/fakeadb'; DNSSD='$T/fakednssd'; PHONE_SERIAL=SER1; DNSSD_BROWSE_SEC=3; DNSSD_QUERY_SEC=2
PHONE_IP=192.168.0.18; PHONE_TS_IP=100.107.190.45; HOTSPOT_SSID=none; LOGF='$T/log'; LAN_IP_FILE='$T/state/lan'
log(){ echo \"\$1\" >> \"\$LOGF\"; }; networksetup(){ :; }; route(){ :; }
sleep(){ local i=0; while [ ! -e '$T/done' ] && [ \$i -lt 100 ]; do command sleep 0.05; i=\$((i+1)); done; rm -f '$T/done'; }
$run
$fn
$sof
$lan
$rim
$idn
$ens"

check() { # name got want [want_calls 파일 내용] [elapsed]
  local ok=1
  [ "$2" = "$3" ] || ok=0
  [ -z "$4" ] || [ "$(cat "$T/calls" 2>/dev/null)" = "$4" ] || ok=0
  [ "${5:-0}" -lt 8 ] || ok=0
  # 남은 가짜 dns-sd 는 기록해 둔 PID 로만 판정·정리한다 — 이름 패턴(pkill -f)은 무관한 프로세스를 죽인다(리뷰 2R)
  local pid; for pid in $(cat "$T/pids" 2>/dev/null); do kill -0 "$pid" 2>/dev/null && { ok=0; kill "$pid" 2>/dev/null; }; done
  : > "$T/pids"
  if [ "$ok" = 1 ]; then echo "PASS $1"
  else echo "FAIL $1 (want [$3] got [$2] ${5:-0}초, dns-sd 호출: $(tr '\n' '|' < "$T/calls" 2>/dev/null))"; fails=$((fails+1)); fi
}
ep() { # name want [want_calls]
  : > "$T/calls"; rm -f "$T/done"; local s e got
  s=$(date +%s); got=$(bash -c "$PRE
tls_endpoints" | tr '\n' ' ' | sed 's/ $//'); e=$(date +%s)
  check "$1" "$got" "$2" "$3" $((e-s))
}
CALLS_OK='-B _adb-tls-connect._tcp local.
-L adb-SER1-wFZOh4 _adb-tls-connect._tcp local.
-G v4 Android_X.local.'
CALLS_B='-B _adb-tls-connect._tcp local.'

echo "── tls_endpoints"
echo "adb-SER1-abc	_adb-tls-connect._tcp	192.168.0.18:40603" > "$T/adb_out"
: > "$T/b_out"; : > "$T/l_out"; : > "$T/g_out"
ep "adb 탐색에 이 폰이 있으면 그대로 쓰고 dns-sd 는 안 부름" "192.168.0.18:40603" ""

: > "$T/adb_out"
{ echo "$B_HDR"; b_line adb-SER1-wFZOh4; } > "$T/b_out"; echo "$L_OK" > "$T/l_out"; { echo "$G_HDR"; g_line 192.168.0.18; } > "$T/g_out"
ep "adb 탐색이 비면 dns-sd 로 주소:포트(호출 인자·안 끝나는 dns-sd 정리까지)" "192.168.0.18:38937" "$CALLS_OK"

echo "adb-SER1-abc	_adb-tls-pairing._tcp	192.168.0.18:44855" > "$T/adb_out"
ep "adb 탐색에 페어링 항목만 있으면 빈 것으로 보고 dns-sd 로" "192.168.0.18:38937" "$CALLS_OK"

echo "adb-OTHER9-zzz	_adb-tls-connect._tcp	192.168.0.77:41000" > "$T/adb_out"
ep "adb 탐색에 다른 기기만 있으면 그 항목 + dns-sd 로 찾은 이 폰" "192.168.0.77:41000 192.168.0.18:38937" "$CALLS_OK"
: > "$T/adb_out"

{ echo "$G_HDR"; g_line 218.38.137.27; g_line 192.168.0.18; } > "$T/g_out"
ep "주소 조회가 공인 IP 를 먼저 내도 사설 주소만" "192.168.0.18:38937" "$CALLS_OK"

{ echo "$G_HDR"; g_line 192.168.0.18; g_line 100.107.190.45; g_line 192.168.0.18; g_line 100.128.0.1; g_line 172.32.0.1; } > "$T/g_out"
ep "사설·CGNAT 주소는 전부, 중복 없이(대역 밖 100.128·172.32 는 버림)" "100.107.190.45:38937 192.168.0.18:38937" "$CALLS_OK"

{ echo "$G_HDR"; g_line 192.168.0.18 Rmv; } > "$T/g_out"
ep "주소 조회의 Rmv 줄은 쓰지 않음" "" "$CALLS_OK"
{ echo "$G_HDR"; g_line 192.168.0.18; } > "$T/g_out"

{ echo "$B_HDR"; b_line adb-SER1-wFZOh4 Rmv; } > "$T/b_out"
ep "광고의 Rmv 줄은 쓰지 않음(조회도 안 함)" "" "$CALLS_B"

{ echo "$B_HDR"; b_line adb-OTHER9-zzzzzz; } > "$T/b_out"
ep "다른 시리얼 광고는 고르지 않음(조회도 안 함)" "" "$CALLS_B"

{ echo "$B_HDR"; b_line adb-SER1-wFZOh4; b_line adb-SER1-wFZOh4; } > "$T/b_out"
ep "같은 광고가 두 번 떠도 한 번만" "192.168.0.18:38937" "$CALLS_OK"

{ echo "$B_HDR"; b_line adb-SER1-wFZOh4; } > "$T/b_out"; : > "$T/l_out"
ep "포트 조회가 비면 내지 않음" "" "-B _adb-tls-connect._tcp local.
-L adb-SER1-wFZOh4 _adb-tls-connect._tcp local."

echo "$L_OK" > "$T/l_out"; echo "$G_HDR" > "$T/g_out"
ep "주소 조회가 비면 내지 않음" "" "$CALLS_OK"

: > "$T/b_out"
ep "광고가 없으면 빈 출력" "" "$CALLS_B"

echo "── ensure_device 배선"
ed() { # name want_out want_adb_grep(있어야 할 호출, 빈 값이면 미검사) want_log_grep
  : > "$T/calls"; : > "$T/adb_calls"; : > "$T/log"; rm -f "$T/done"; local s e got ok=1
  s=$(date +%s); got=$(bash -c "$PRE
ensure_device" | tr '\n' ' ' | sed 's/ $//'); e=$(date +%s)
  [ -z "$3" ] || grep -qF -- "$3" "$T/adb_calls" || ok=0
  [ -z "$4" ] || grep -qF -- "$4" "$T/log" || ok=0
  [ "$ok" = 1 ] && check "$1" "$got" "$2" "" $((e-s)) || { echo "FAIL $1 (adb 호출·로그 불일치: $(tr '\n' '|' < "$T/adb_calls"))"; fails=$((fails+1)); }
}
: > "$T/adb_out"; { echo "$B_HDR"; b_line adb-SER1-wFZOh4; } > "$T/b_out"; echo "$L_OK" > "$T/l_out"
{ echo "$G_HDR"; g_line 192.168.0.18; } > "$T/g_out"; echo "192.168.0.18:38937" > "$T/connect_ok"; echo SER1 > "$T/serial_of"
ed "5555 가 닫혀도 dns-sd 로 찾은 알려진 IP 접속점에 붙음" "192.168.0.18:38937" "connect 192.168.0.18:38937" ""

{ echo "$G_HDR"; g_line 192.168.7.55; } > "$T/g_out"; echo "192.168.7.55:38937" > "$T/connect_ok"
ed "IP 가 바뀌어도 시리얼이 맞으면 붙고 기록" "192.168.7.55:38937" "-s 192.168.7.55:38937 shell getprop ro.serialno" "IP 변경 감지"

echo "192.168.7.55:5555" > "$T/connect_ok"
ed "다음 셸에서도 확인된 LAN 주소를 우선 재사용" "192.168.7.55:5555" "-s 192.168.7.55:5555 shell getprop ro.serialno" ""
if [ "$(cat "$T/state/lan" 2>/dev/null)" != "192.168.7.55" ]; then
  echo "FAIL 확인된 DHCP 주소를 보존하지 못함"; fails=$((fails+1))
fi

echo "192.168.7.55:38937" > "$T/connect_ok"
echo OTHER9 > "$T/serial_of"
ed "시리얼이 다르면 붙지 않고 연결 해제" "" "disconnect 192.168.7.55:38937" ""

: > "$T/connect_ok"; echo SER1 > "$T/serial_of"
ed "접속이 안 되면 빈 출력" "" "connect 192.168.7.55:38937" ""

echo "── 낯선 주소(Tailscale) 신원 확인 무응답"
rm -f "$T/state/lan"; : > "$T/b_out"; : > "$T/serial_of"; echo "100.107.190.45:5555" > "$T/connect_ok"
ed "새로 붙인 연결이 신원 확인에 무응답이면 끊음" "" "disconnect 100.107.190.45:5555" "응답 없음(3회)"
echo "100.107.190.45:5555" > "$T/already"
ed "이미 붙어 있던 연결(다른 작업 사용 중)은 무응답이어도 끊지 않음" "" "connect 100.107.190.45:5555" "끊지 않음"
if grep -qF "disconnect 100.107.190.45:5555" "$T/adb_calls"; then
  echo "FAIL 사용 중인 기존 연결을 끊음"; fails=$((fails+1))
fi
echo OTHER9 > "$T/serial_of"
ed "이미 붙어 있던 연결이라도 시리얼이 다르면 끊음" "" "disconnect 100.107.190.45:5555" "시리얼 불일치"
rm -f "$T/already"

echo "── TLS 재발견 경로의 신원 판정(5555 경로와 같은 판정)"
: > "$T/connect_ok"; : > "$T/serial_of"
{ echo "$B_HDR"; b_line adb-SER1-wFZOh4; } > "$T/b_out"; { echo "$G_HDR"; g_line 192.168.7.55; } > "$T/g_out"
echo "192.168.7.55:38937" > "$T/already"
ed "TLS 경로도 이미 붙어 있던 연결은 무응답이어도 끊지 않음" "" "connect 192.168.7.55:38937" "끊지 않음"
if grep -qF "disconnect 192.168.7.55:38937" "$T/adb_calls"; then
  echo "FAIL TLS 경로가 사용 중인 기존 연결을 끊음"; fails=$((fails+1))
fi
rm -f "$T/already"; : > "$T/b_out"

echo "── 학습한 LAN 주소"
mkdir -p "$T/state"; : > "$T/connect_ok"
echo 192.168.7.55 > "$T/state/lan"
printf '192.168.7.55:5555\tdevice\n' > "$T/devices_out"; echo OTHER9 > "$T/serial_of"
ed "학습 주소에 붙은 기기라도 시리얼이 다르면 쓰지 않음" "" "-s 192.168.7.55:5555 shell getprop ro.serialno" ""
echo SER1 > "$T/serial_of"
printf '192.168.0.18:5555\tdevice\n192.168.7.55:5555\tdevice\n' > "$T/devices_out"
ed "학습 주소가 알려진 주소보다 먼저(시리얼 확인 뒤)" "192.168.7.55:5555" "-s 192.168.7.55:5555 shell getprop ro.serialno" ""
: > "$T/devices_out"
echo 100.64.0.9 > "$T/state/lan"
ed "학습 파일 값이 LAN 주소가 아니면 후보에 넣지 않음" "" "connect 192.168.0.18:5555" ""
if grep -qF "100.64.0.9" "$T/adb_calls"; then echo "FAIL LAN 아닌 학습 값을 후보로 씀"; fails=$((fails+1)); fi
echo 192.168.0.18 > "$T/state/lan"
ed "학습 값이 알려진 주소와 같으면 중복 접속 시도 안 함" "" "connect 192.168.0.18:5555" ""
if [ "$(grep -cxF "connect 192.168.0.18:5555" "$T/adb_calls")" != 1 ]; then echo "FAIL 같은 주소 중복 접속 시도"; fails=$((fails+1)); fi
rm -rf "$T/state"   # 저장 쪽이 폴더부터 만들게 해서 폴더 권한(umask 077 → 700)도 본다
{ echo "$B_HDR"; b_line adb-SER1-wFZOh4; } > "$T/b_out"; { echo "$G_HDR"; g_line 10.20.30.40; } > "$T/g_out"
echo "10.20.30.40:38937" > "$T/connect_ok"
ed "재발견한 사설 주소는 저장" "10.20.30.40:38937" "" "IP 변경 감지"
[ "$(cat "$T/state/lan" 2>/dev/null)" = "10.20.30.40" ] || { echo "FAIL 재발견 주소 미저장"; fails=$((fails+1)); }
m=$(stat -f %Lp "$T/state/lan" 2>/dev/null || stat -c %a "$T/state/lan")
[ "$m" = 600 ] || { echo "FAIL 학습 파일 권한 $m (600 이어야)"; fails=$((fails+1)); }
m=$(stat -f %Lp "$T/state" 2>/dev/null || stat -c %a "$T/state")
[ "$m" = 700 ] || { echo "FAIL 학습 폴더 권한 $m (700 이어야)"; fails=$((fails+1)); }
ls "$T/state" | grep -q '\.' && { echo "FAIL 임시 파일이 남음: $(ls "$T/state")"; fails=$((fails+1)); }
rm -f "$T/state/lan"
{ echo "$G_HDR"; g_line 100.64.0.9; } > "$T/g_out"; echo "100.64.0.9:38937" > "$T/connect_ok"
ed "재발견 주소가 사설 LAN 이 아니면 저장 안 함" "100.64.0.9:38937" "" "IP 변경 감지"
[ -e "$T/state/lan" ] && { echo "FAIL LAN 아닌 재발견 주소를 저장"; fails=$((fails+1)); }
: > "$T/b_out"
echo "fails=$fails"; exit $fails
