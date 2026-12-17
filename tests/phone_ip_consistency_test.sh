#!/bin/bash
# 사용: bash tests/phone_ip_consistency_test.sh [레포 폴더]
# 폰 기본 주소가 다섯 곳에 흩어져 있다. 한 곳만 바뀌면(.18 사건) 수동 도구가 옛 주소로 간다 — 전부 같은지 본다(#16).
W="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
ip='[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+'
pick() { grep -oE "$2" "$W/$1" | grep -oE "$ip" | sort -u; }
fails=0; ref=""
chk() { # 이름 파일 정규식
  local got; got=$(pick "$2" "$3")
  if [ "$(printf '%s\n' "$got" | grep -c .)" != 1 ]; then echo "FAIL $1: 주소를 하나로 못 찾음 ('${got//$'\n'/ }')"; fails=$((fails+1)); return; fi
  [ -z "$ref" ] && ref="$got"
  if [ "$got" = "$ref" ]; then echo "PASS $1: $got"; else echo "FAIL $1: $got (다른 곳은 $ref)"; fails=$((fails+1)); fi
}
chk "데몬 기본값"        scripts/t33a-auto-tcpip.sh       "PHONE_IP=\"\\\$\{T33A_IP:-$ip\}\""
chk "launchd plist"      scripts/com.ateam.t33a-tcpip.plist "<string>$ip</string>"
chk "t33a.sh"            t33a.sh                          "^PHONE=\"$ip:5555\""
chk "t33a-revive.sh"     scripts/t33a-revive.sh           "$ip:5555"
chk "README"             README.md                        "폰 IP 기본 $ip"
# 폰 시리얼 기본값: 수동 도구 공용(phone_serial.sh)과 데몬 두 곳뿐이고 같은 값이어야 한다. 빈 값이면 패턴이 안 맞아 FAIL
ser='[A-Z0-9]{6,}'
spick() { grep -oE "T33A_SERIAL:-$ser\}" "$W/$1" | sed 's/.*:-//; s/}$//' | sort -u; }
sref=""
schk() {
  local got; got=$(spick "$2")
  if [ "$(printf '%s\n' "$got" | grep -c .)" != 1 ]; then echo "FAIL 시리얼 $1: 기본값을 하나로 못 찾음 ('${got//$'\n'/ }')"; fails=$((fails+1)); return; fi
  [ -z "$sref" ] && sref="$got"
  if [ "$got" = "$sref" ]; then echo "PASS 시리얼 $1: $got"; else echo "FAIL 시리얼 $1: $got (다른 곳은 $sref)"; fails=$((fails+1)); fi
}
schk "수동 도구 공용" scripts/phone_serial.sh
schk "데몬"           scripts/t33a-auto-tcpip.sh
# 다른 스크립트가 제 기본값을 다시 두면 한 곳만 바뀌는 일이 또 생긴다
extra=$(cd "$W" && grep -rlE 'T33A_SERIAL:-' --include='*.sh' . | grep -vE '^\./(scripts/phone_serial\.sh|scripts/t33a-auto-tcpip\.sh|tests/[^/]*_test\.sh)$')
if [ -z "$extra" ]; then echo "PASS 시리얼 기본값은 두 곳에만"; else echo "FAIL 시리얼 기본값을 따로 둔 파일: ${extra//$'\n'/ }"; fails=$((fails+1)); fi
echo "fails=$fails"; exit $fails
