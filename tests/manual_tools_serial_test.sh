#!/bin/bash
# 사용: bash tests/manual_tools_serial_test.sh [레포 폴더]. 실제 adb 는 부르지 않는다.
# 수동 도구(t33a.sh·t33a-revive.sh)가 폰 시리얼이 맞을 때만 명령을 보내는지 본다(#16).
W="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# 가짜 adb 는 T33A_ADB 로 넘긴다. 대상이 그 변수를 안 쓰면 진짜 폰에 명령이 나가므로(2026-12-13 사고) 실행 전에 멈춘다.
for f in "$W/t33a.sh" "$W/scripts/t33a-revive.sh"; do
  grep -qF 'ADB="${T33A_ADB:-adb}"' "$f" || { echo "ABORT: $f 가 T33A_ADB 를 쓰지 않음"; exit 2; }
  if grep -vE '^[[:space:]]*(#|echo )' "$f" | grep -nE '(^|[^A-Za-z_"$:.-])adb [a-z-]|/adb'; then echo "ABORT: $f 에 adb 직접 호출이 남음"; exit 2; fi
done
cat > "$T/fakeadb" <<EOF
#!/bin/bash
echo "\$*" >> "$T/calls"
case "\$*" in
  connect*) echo "connected to \$2" ;;
  *"getprop ro.serialno") if [ "\$(head -1 "$T/serial")" = - ]; then sed 1d "$T/serial" > "$T/serial2"; mv "$T/serial2" "$T/serial"; else cat "$T/serial"; fi ;;
  *"t33a_remap status") echo "Running (PID 1)" ;;
  *relay_hb*) echo 1 ;;
esac
EOF
chmod +x "$T/fakeadb"
unset T33A_ADDR; export T33A_SERIAL=SER1 T33A_ADB="$T/fakeadb"
fails=0
t() { # name serial(빈 값=계속 무응답, '-' 줄=그 차례만 무응답) want(0=명령 나감·성공, 1=명령 0건·실패) 명령...
  local name="$1" want="$3" rc n ok=0; printf '%s' "$2" > "$T/serial"; shift 3; : > "$T/calls"
  bash "$@" >/dev/null 2>&1; rc=$?
  n=$(grep -E '^-s ' "$T/calls" | grep -vcE 'getprop ro.serialno$|get-state$')
  if [ "$want" = 0 ]; then [ "$rc" = 0 ] && [ "$n" -gt 0 ] && ok=1; else [ "$rc" != 0 ] && [ "$n" = 0 ] && [ -s "$T/calls" ] && ok=1; fi
  if [ "$ok" = 1 ]; then echo "PASS $name"; else echo "FAIL $name (rc=$rc 명령 ${n}건)"; fails=$((fails+1)); fi
}
for c in start stop status watchdog; do
  t "t33a.sh $c: 시리얼이 맞으면 실행"   SER1   0 "$W/t33a.sh" $c
  t "t33a.sh $c: 다른 기기면 명령 0건"   OTHER9 1 "$W/t33a.sh" $c
  t "t33a.sh $c: 무응답이면 명령 0건"    ""     1 "$W/t33a.sh" $c
done
t "t33a.sh: 막 붙은 직후 두 번 무응답 뒤 맞으면 실행" $'-\n-\nSER1' 0 "$W/t33a.sh" start
t "revive: 막 붙은 직후 두 번 무응답 뒤 맞으면 실행" $'-\n-\nSER1' 0 "$W/scripts/t33a-revive.sh"
t "revive: 시리얼이 맞으면 실행"  SER1   0 "$W/scripts/t33a-revive.sh"
t "revive: 다른 기기면 명령 0건"  OTHER9 1 "$W/scripts/t33a-revive.sh"
t "revive: 무응답이면 명령 0건"   ""     1 "$W/scripts/t33a-revive.sh"
echo "fails=$fails"; exit $fails
