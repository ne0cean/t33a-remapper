#!/bin/bash
# 사용: bash tests/probe_serial_test.sh [레포 폴더]. 실제 adb 는 부르지 않는다.
# 수동 탐침(tests/manual/phone_probe_sdcard_sync.sh)이 시리얼이 폰인 연결에만 명령을 보내는지 본다(#16).
W="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
P="$W/tests/manual/phone_probe_sdcard_sync.sh"
# 가짜 adb 는 ADB 변수로 넘긴다. 대상이 그 변수를 안 쓰면 진짜 폰에 명령이 나가므로(2026-12-13 사고) 실행 전에 멈춘다.
grep -qF 'ADB="${ADB:-adb}"' "$P" || { echo "ABORT: 탐침이 ADB 변수를 쓰지 않음"; exit 2; }
if grep -vE '^[[:space:]]*(#|echo )' "$P" | grep -nE '(^|[^A-Za-z_"$:.-])adb [a-z-]|/adb'; then echo "ABORT: 탐침에 adb 직접 호출이 남음"; exit 2; fi
# devs: 줄마다 "연결이름 시리얼". blank: 숫자만큼 시리얼 질의에 빈 응답(막 붙은 직후 흉내)
# 공용 파일도 같은 규칙 — 여기 맨 adb 가 들어오면 가짜를 우회해 진짜 폰에 닿는다(#23)
L="$W/scripts/phone_serial.sh"
if [ -f "$L" ] && grep -vE '^[[:space:]]*(#|echo )' "$L" | grep -nE '(^|[^A-Za-z_"$:.-])adb [a-z-]|/adb'; then echo "ABORT: $L 에 adb 직접 호출이 남음"; exit 2; fi
cat > "$T/fakeadb" <<EOF
#!/bin/bash
echo "\$*" >> "$T/calls"
case "\$*" in
  devices) echo "List of devices attached"; awk '{print \$1"\tdevice"}' "$T/devs" ;;
  *"getprop ro.serialno")
    n=\$(cat "$T/blank"); if [ "\$n" -gt 0 ]; then echo \$((n-1)) > "$T/blank"; exit 0; fi
    awk -v d="\$2" '\$1==d{print \$2}' "$T/devs" ;;
  *termux_ctrl.req*) echo /sdcard/Download/termux_ctrl.req ;;   # 통로 바쁨 → 탐침이 곧 멈춘다(시험 시간 단축)
esac
EOF
chmod +x "$T/fakeadb"
export ADB="$T/fakeadb" T33A_SERIAL=SER1 HOLD=0
fails=0
sent_to() { grep -E '^-s ' "$T/calls" | grep -vE 'getprop ro.serialno$' | awk '{print $2}' | sort -u | tr '\n' ' '; }
t() { # 이름 devs blank 기대(phone1=그 연결에만 명령·성공, none=명령 0건·실패) [대상]
  local name="$1" want="$4" rc ok=0; printf '%b' "$2" > "$T/devs"; echo "$3" > "$T/blank"; : > "$T/calls"; shift 4
  bash "$P" "$@" >/dev/null 2>&1; rc=$?
  if [ "$want" = none ]; then [ "$rc" != 0 ] && [ -z "$(sent_to)" ] && [ -s "$T/calls" ] && ok=1
  else [ "$(sent_to)" = "$want " ] && ok=1; fi
  if [ "$ok" = 1 ]; then echo "PASS $name"; else echo "FAIL $name (rc=$rc 보낸 곳: $(sent_to))"; fails=$((fails+1)); fi
}
t "대상 없음: 남의 기기가 먼저 있어도 폰에만"   'other1 OTHER9\nphone1 SER1\n' 0 phone1
t "대상 없음: 남의 기기뿐이면 명령 0건"         'other1 OTHER9\n'              0 none
t "대상 없음: 기기 없으면 명령 0건"             ''                             0 none
t "대상 지정: 폰이면 실행"                      'other1 OTHER9\nphone1 SER1\n' 0 phone1 phone1
t "대상 지정: 남의 기기면 명령 0건"             'other1 OTHER9\nphone1 SER1\n' 0 none   other1
t "대상 지정: 무응답이면 명령 0건"              'ghost1 \n'                    0 none   ghost1
t "막 붙은 직후 두 번 무응답 뒤 맞으면 실행"    'phone1 SER1\n'                2 phone1 phone1
echo "fails=$fails"; exit $fails
