#!/bin/bash
# T33A Remote Key Remapper — Mac 원클릭 빌드+배포+실행
# Usage: ./t33a.sh [start|stop|status|setup|deploy|watchdog]

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ZIG="$HOME/tools/zig-macos-aarch64-0.14.0/zig"
SRC="$SCRIPT_DIR/src/t33a_remap.c"
BUILD="$SCRIPT_DIR/build/t33a_remap"
PHONE="192.168.0.4:5555"
ADB="${T33A_ADB:-adb}"   # 시험이 가짜 adb 를 넣는 자리
GIT="${T33A_GIT:-git}"   # 시험이 가짜 git 을 넣는 자리(push 가 진짜 원격에 나가지 않게)
BIN="/data/local/tmp/t33a_remap"
CONF="$SCRIPT_DIR/t33a.conf"
REMOTE_CONF="/data/local/tmp/t33a.conf"
WATCHDOG_SCRIPT="/data/data/com.termux/files/home/t33a-remapper/scripts/t33a_watchdog.sh"

. "$SCRIPT_DIR/scripts/phone_serial.sh" || { echo "phone_serial.sh 를 못 읽음 — 폰 확인 불가, 아무것도 보내지 않음" >&2; exit 2; }; [ -n "${PHONE_SERIAL:-}" ] || { echo "폰 시리얼 기본값 없음 — 아무것도 보내지 않음" >&2; exit 2; }   # PHONE_SERIAL·serial_of·find_phone·drop_if_new

connect() {
    local out s
    out=$("$ADB" connect "$PHONE" 2>/dev/null)
    printf '%s' "$out" | grep -q "connected" || {
        echo "Phone not reachable. Check WiFi or re-enable: adb tcpip 5555"
        exit 1
    }
    # 공유기 예약이 사라지면 이 주소가 남의 기기일 수 있다 — 시리얼이 맞을 때만 명령을 보낸다(#16)
    s=$(serial_of "$PHONE")
    [ "$s" = "$PHONE_SERIAL" ] || {
        drop_if_new "$PHONE" "$out" "$s"
        echo "Not the phone: $PHONE serial '${s:-no response}' (expected $PHONE_SERIAL). No further commands sent."
        exit 1
    }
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
        "$GIT" -C "$SCRIPT_DIR" push origin main   # 부른 폴더가 아니라 이 레포를 올린다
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
