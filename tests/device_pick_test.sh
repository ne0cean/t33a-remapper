#!/bin/bash
# 사용: bash tests/device_pick_test.sh [레포 폴더]. 실제 adb·git push 는 부르지 않는다.
# 여러 기기가 adb 에 붙어 있을 때 push·setup·매핑 추가가 시리얼이 폰인 기기에만 명령을 보내는지 본다(#16).
W="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# 가짜 adb 는 T33A_ADB 로, 가짜 git 은 T33A_GIT 로 넘긴다. 안 먹히면 진짜 폰·원격에 나가므로 실행 전에 멈춘다(2026-12-13 사고)
grep -qF 'GIT="${T33A_GIT:-git}"' "$W/t33a.sh" && ! grep -qE '^[[:space:]]*git ' "$W/t33a.sh" || { echo "ABORT: t33a.sh 가 T33A_GIT 를 쓰지 않음"; exit 2; }
for f in "$W/t33a.sh" "$W/scripts/t33a_add_mapping.sh"; do
  grep -qF 'ADB="${T33A_ADB:-adb}"' "$f" || { echo "ABORT: $f 가 T33A_ADB 를 쓰지 않음"; exit 2; }
  if grep -vE '^[[:space:]]*(#|echo )' "$f" | grep -nE '(^|[^A-Za-z_"$:.-])adb [a-z-]|/adb|which adb'; then echo "ABORT: $f 에 adb 직접 호출이 남음"; exit 2; fi
done
# 공용 파일도 같은 규칙 — 여기 맨 adb 가 들어오면 가짜를 우회해 진짜 폰에 닿는다(#23)
L="$W/scripts/phone_serial.sh"
if [ -f "$L" ] && grep -vE '^[[:space:]]*(#|echo )' "$L" | grep -nE '(^|[^A-Za-z_"$:.-])adb [a-z-]|/adb'; then echo "ABORT: $L 에 adb 직접 호출이 남음"; exit 2; fi
cat > "$T/fakegit" <<EOF
#!/bin/bash
echo "git \$*" >> "$T/calls"
EOF
# devs 파일: 줄마다 "연결이름 그 기기의 시리얼"
cat > "$T/fakeadb" <<EOF
#!/bin/bash
echo "\$*" >> "$T/calls"
ser() { awk -v d="\$1" '\$1==d{print \$2}' "$T/devs"; }
case "\$*" in
  devices) echo "List of devices attached"; awk '{print \$1"\tdevice"}' "$T/devs" ;;
  connect*) echo "connected to \$2" ;;
  "-s "*" tcpip 5555") [ -n "\$(ser "\$2")" ] || { echo "error: device '\$2' not found" >&2; exit 1; } ;;
  *"getprop ro.serialno") ser "\$2" ;;
  *t33a.status*) echo active ;;
  *relay_hb*) echo 1 ;;
  *"tail -f"*) sleep 6 ;;   # 진짜 tail -f 처럼 버텨야 스크립트의 kill 이 성공한다
esac
EOF
chmod +x "$T/fakeadb" "$T/fakegit"
export T33A_SERIAL=SER1 T33A_ADB="$T/fakeadb" T33A_GIT="$T/fakegit"
fails=0
ok() { echo "PASS $1"; }
no() { echo "FAIL $1"; fails=$((fails+1)); }
run() { local rc; printf '%b' "$1" > "$T/devs"; : > "$T/calls"; shift; "$@" >/dev/null 2>&1; rc=$?; chk_bare "${*: -1}"; return $rc; }
# 명령(시리얼 질의 제외)이 간 연결 이름들
sent_to() { grep -E '^-s ' "$T/calls" | grep -vE 'getprop ro.serialno$' | awk '{print $2}' | sort -u | tr '\n' ' '; }
# -s 없이 나간 기기 명령(진짜 adb 에선 기기 하나면 그 기기로 간다) — 어느 경우든 0건이어야 한다
bare() { grep -cE '^(shell|push|pull|tcpip|install|reboot)( |$)' "$T/calls"; }
chk_bare() { [ "$(bare)" = 0 ] || no "$1: -s 없는 기기 명령 $(bare)건"; }

run 'other1 OTHER9\nphone1 SER1\n' bash "$W/t33a.sh" push
grep -qxF "git -C $W push origin main" "$T/calls" && ok "push: 부른 폴더가 아니라 이 레포를 올림" || no "push: git -C <레포> push (기록: $(grep '^git' "$T/calls"))"
[ "$(sent_to)" = "phone1 " ] && grep -q '^-s phone1 shell echo update' "$T/calls" && ok "push: 남의 기기가 먼저 있어도 폰에만 트리거" || no "push: 폰에만 트리거 (보낸 곳: $(sent_to))"
run 'other1 OTHER9\n' bash "$W/t33a.sh" push
[ -z "$(sent_to)" ] && ok "push: 남의 기기뿐이면 트리거 0건" || no "push: 남의 기기뿐 (보낸 곳: $(sent_to))"
run '' bash "$W/t33a.sh" push; rc=$?
[ -z "$(sent_to)" ] && [ "$rc" = 0 ] && ok "push: 기기 없으면 트리거 0건·정상 종료" || no "push: 기기 없음 (rc=$rc)"

run 'otherusb OTHER9\nSER1 SER1\n192.168.0.4:5555 SER1\n' bash "$W/t33a.sh" setup; rc=$?
grep -qx -- '-s SER1 tcpip 5555' "$T/calls" && ! grep -qE '^(-s otherusb )?tcpip' "$T/calls" && [ "$rc" = 0 ] && ok "setup: 폰 USB 에만 tcpip" || no "setup: 폰 USB 에만 tcpip (rc=$rc)"
run 'otherusb OTHER9\n' bash "$W/t33a.sh" setup; rc=$?
! grep -qE '^(-s otherusb )?tcpip' "$T/calls" && ! grep -q '^connect' "$T/calls" && [ "$rc" != 0 ] && ok "setup: 폰 USB 없으면 남의 기기에 tcpip 0건·실패" || no "setup: 폰 USB 없음 (rc=$rc)"

# 매핑 추가는 입력을 받는다: keycode·X·Y·동작·확인
run 'other1 OTHER9\nphone1 SER1\n' bash "$W/scripts/t33a_add_mapping.sh" <<< $'114\n10\n20\ntap\ny'; rc=$?
[ "$rc" = 0 ] && [ "$(sent_to)" = "phone1 " ] && grep -q "^-s phone1 shell echo '114 tap 10 20' >>" "$T/calls" && ok "매핑 추가: 폰에만 기록" || no "매핑 추가: 폰에만 (rc=$rc 보낸 곳: $(sent_to))"
run 'other1 OTHER9\n' bash "$W/scripts/t33a_add_mapping.sh" <<< $'114\n10\n20\ntap\ny'; rc=$?
[ "$rc" != 0 ] && [ -z "$(sent_to)" ] && ok "매핑 추가: 폰 없으면 명령 0건·실패" || no "매핑 추가: 폰 없음 (rc=$rc 보낸 곳: $(sent_to))"
echo "fails=$fails"; exit $fails
