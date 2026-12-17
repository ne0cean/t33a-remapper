# phone_serial.sh — 수동 도구(t33a.sh·t33a-revive.sh·t33a_add_mapping.sh·수동 탐침)가 source 하는 폰 신원 확인 한 곳(#16).
# 부르는 쪽이 ADB 를 먼저 정한다. 폰 시리얼 기본값은 여기 하나뿐이다(데몬 t33a-auto-tcpip.sh 는 따로 두고 시험이 일치를 본다).
PHONE_SERIAL="${T33A_SERIAL:-R3CXA0DKVVV}"

# 연결 이름의 시리얼. 막 붙은 직후의 빈 응답은 1초 간격으로 최대 3번 묻는다. 값이 오면 다시 묻지 않는다. 끝내 비면 빈 문자열.
serial_of() {
    local s i
    for i in 1 2 3; do
        s=$("$ADB" -s "$1" shell getprop ro.serialno 2>/dev/null | tr -d '\r\n ')
        [ -n "$s" ] && break
        [ "$i" -lt 3 ] && sleep 1
    done
    printf '%s\n' "$s"
}

# adb devices 중 시리얼이 폰인 첫 연결(USB·Wi-Fi·mDNS 어느 길이든). 남의 기기 연결이 서버에 남아 있어도 고르지 않는다.
find_phone() {
    local d
    for d in $("$ADB" devices 2>/dev/null | awk 'NR>1 && $2=="device"{print $1}'); do
        [ -n "$PHONE_SERIAL" ] && [ "$(serial_of "$d")" = "$PHONE_SERIAL" ] && { printf '%s\n' "$d"; return 0; }
    done
    return 1
}

# 방금 이 도구가 새로 붙인 연결(connect 출력에 "already" 없음)이 폰이 아니면 끊는다 — 남의 기기 연결을 서버에 남기지 않는다.
# 이미 있던 연결은 다른 작업이 쓰는 중일 수 있어 그대로 둔다(데몬 identity_ok 와 같은 원칙).
# 무응답(빈 시리얼, $3)은 막 다시 뜨는 폰이거나 허용 창을 기다리는 폰일 수 있어 끊지 않는다 — 명령은 어차피 안 나간다.
drop_if_new() {
    [ -n "$3" ] || return 0
    printf '%s' "$2" | grep -qi "already" || "$ADB" disconnect "$1" >/dev/null 2>&1
}
