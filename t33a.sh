#!/bin/bash
# T33A Remote Key Remapper — Mac 원클릭 빌드+배포+실행
# Usage: ./t33a.sh [start|stop|status|setup|deploy|watchdog]

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ZIG="$HOME/tools/zig-macos-aarch64-0.14.0/zig"
SRC="$SCRIPT_DIR/src/t33a_remap.c"
BUILD="$SCRIPT_DIR/build/t33a_remap"
PHONE="192.168.0.4:5555"
PHONE_SERIAL="${T33A_SERIAL:-R3CXA0DKVVV}"
ADB="${T33A_ADB:-adb}"   # 시험이 가짜 adb 를 넣는 자리
GIT="${T33A_GIT:-git}"   # 시험이 가짜 git 을 넣는 자리(push 가 진짜 원격에 나가지 않게)
BIN="/data/local/tmp/t33a_remap"
CONF="$SCRIPT_DIR/t33a.conf"
REMOTE_CONF="/data/local/tmp/t33a.conf"
WATCHDOG_SCRIPT="/data/data/com.termux/files/home/t33a-remapper/scripts/t33a_watchdog.sh"

connect() {
    "$ADB" connect "$PHONE" 2>/dev/null | grep -q "connected" || {
        echo "Phone not reachable. Check WiFi or re-enable: adb tcpip 5555"
        exit 1
    }
    # 공유기 예약이 사라지면 이 주소가 남의 기기일 수 있다 — 시리얼이 맞을 때만 명령을 보낸다(#16). 막 붙은 직후의 빈 응답은 다시 묻는다
    local s i
    for i in 1 2 3; do
        s=$("$ADB" -s "$PHONE" shell getprop ro.serialno 2>/dev/null | tr -d '\r\n ')
        [ -n "$s" ] && break
        sleep 1
    done
    [ "$s" = "$PHONE_SERIAL" ] || {
        echo "Not the phone: $PHONE serial '${s:-no response}' (expected $PHONE_SERIAL). Nothing sent."
        exit 1
    }
}

# adb devices 중 시리얼이 폰인 첫 연결(USB·Wi-Fi·mDNS 어느 길이든). 남의 기기 연결이 서버에 남아 있어도 고르지 않는다(#16)
find_phone() {
    local d s
    for d in $("$ADB" devices 2>/dev/null | awk 'NR>1 && $2=="device"{print $1}'); do
        s=$("$ADB" -s "$d" shell getprop ro.serialno 2>/dev/null | tr -d '\r\n ')
        [ "$s" = "$PHONE_SERIAL" ] && { echo "$d"; return 0; }
    done
    return 1
}

build() {
    echo "Building (zig cc → aarch64-linux-musl)..."
    mkdir -p "$SCRIPT_DIR/build"
    "$ZIG" cc -target aarch64-linux-musl -static -o "$BUILD" "$SRC"
    echo "Built: $(file "$BUILD" | cut -d: -f2)"
}

deploy() {
    connect
    # 기존 데몬 정지
    "$ADB" -s "$PHONE" shell "$BIN stop" 2>/dev/null || true
    # 바이너리 및 설정 전송
    "$ADB" -s "$PHONE" push "$BUILD" "$BIN"
    "$ADB" -s "$PHONE" push "$CONF" "$REMOTE_CONF"
    "$ADB" -s "$PHONE" shell "chmod +x $BIN"
    # 새 데몬 시작
    "$ADB" -s "$PHONE" shell "$BIN"
    sleep 1
    "$ADB" -s "$PHONE" shell "$BIN status"
    echo "Deploy complete. Config loaded: $REMOTE_CONF"
}

case "${1:-start}" in
    push)
        # git push + 폰 즉시 update 트리거
        # relay의 cmd 파일 감시를 활용: "update" 쓰면 relay가 t33a_update.sh 실행
        "$GIT" push origin main
        if ADB_DEV=$(find_phone); then
            "$ADB" -s "$ADB_DEV" shell "echo update > /sdcard/Download/t33a_update.trigger"
            echo "폰 update 트리거 전송 완료"
        else
            echo "연결된 폰 없음(시리얼 $PHONE_SERIAL) — 폰이 1분 내 자동 감지"
        fi
        ;;
    start)
        connect
        STATUS=$("$ADB" -s "$PHONE" shell "$BIN status" 2>/dev/null)
        if echo "$STATUS" | grep -q "Running"; then
            echo "Already running. $STATUS"
        else
            "$ADB" -s "$PHONE" shell "$BIN"
            echo "T33A remapper started."
        fi
        ;;
    stop)
        connect
        "$ADB" -s "$PHONE" shell "$BIN stop"
        ;;
    status)
        connect
        "$ADB" -s "$PHONE" shell "$BIN status"
        ;;
    deploy)
        # 빌드 + 배포 + 시작 원클릭
        build
        deploy
        ;;
    setup)
        # 재부팅 후 WiFi ADB 재활성화 (USB 연결 필요)
        # USB 기기 시리얼 = 폰 하드웨어 시리얼. 다른 USB 기기에 tcpip 를 켜지 않는다(#16)
        "$ADB" -s "$PHONE_SERIAL" tcpip 5555 || { echo "USB 로 폰($PHONE_SERIAL)이 안 보임. Nothing sent."; exit 1; }
        sleep 2
        connect
        echo "WiFi ADB enabled. USB can be disconnected."
        ;;
    watchdog)
        connect
        echo "Restarting watchdog on Termux..."
        "$ADB" -s "$PHONE" shell "bash $WATCHDOG_SCRIPT daemon"
        ;;
    *)
        echo "Usage: t33a.sh [start|stop|status|deploy|setup|watchdog]"
        ;;
esac
