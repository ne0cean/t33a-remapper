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
echo "fails=$fails"; exit $fails
