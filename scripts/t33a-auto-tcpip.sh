#!/bin/bash
# T33A 자동 복구 데몬 v7 (Mac launchd: com.ateam.t33a-tcpip)
#
# 역사:
#  v1 수동형 — `adb devices`에 폰이 저절로 뜨기를 기다림(mDNS 자동연결 이벤트 의존).
#     2026-09-11 10:58~11:49 같은 LAN 에 있었는데도 미연결, 17:49 Wi-Fi 재접속
#     announce 를 잡고서야 복구 = 15시간 방치.
#  v2 능동형 — 15s 마다 직접 붙으러 감. 단 파괴적 조치(pkill)를 백오프·재확인 없이 도입.
#  v3 — 1차 리뷰(review-pr) CRITICAL 1·HIGH 2·MEDIUM 2 반영: 백오프, 2차 확인, relay 위임.
#  v4 — 2차 렌즈 적대 리뷰 반영:
#     ① relay 생존 판정을 /proc/<pid>/cmdline 으로 검증 (PID 재사용·stale pidfile 오탐 →
#        "relay 살아있음" 오판 → remap kill 만 반복하며 영구 무복구 되는 경로 차단)
#     ② 헬스 판정 3중화: relay_hb + remap 프로세스 2개(supervisor+worker) + worker
#        heartbeat 신선도. supervisor 는 설계상 영구 생존이라 개수>0 만 보면 worker
#        크래시루프를 영원히 "정상"으로 본다. status=restarting 고착도 이상으로 본다.
#     ③ FAILS 를 디스크에 영속화 — launchd KeepAlive 재기동마다 백오프가 0 으로
#        리셋되어 감속이 무력화되는 경로 차단.
#     ④ 단일 인스턴스 락 — 수동 실행 + launchd 동시 구동 시 서로의 백오프를 우회.
#     ⑤ 플래핑 대응: FAILS 를 0 으로 리셋하지 않고 감쇠. 알림 스로틀도 FAILS 기준.
#     ⑥ 로그 로테이션을 inode 보존(in-place truncate)으로 — launchd 가 잡은 fd 고아화 방지.
#     ⑦ 폰에서 온 status 문자열을 osascript 에 넣기 전 sanitize.
#     ⑧ IP 정규식의 리터럴 dot 이스케이프 + IP 가 바뀌어도 시리얼로 찾아가는 폴백.

#  v5 — 레버 능동 유지: 붙어 있는 동안 무선 디버깅 플래그와 classic 5555 를
#     *고장나기 전에* 켜 둔다. v4 까지는 둘 다 "이상 확정" 분기 안에서만 켰다 —
#     즉 폰이 건강하지만 5555 가 꺼진 상태(재부팅 후 TLS 로만 붙은 경우)를 방치했고,
#     그 상태에서 맥이 자리를 뜨면 폰의 위젯·boot.sh loopback 이 못 붙어 자력복구 불가.
#     tcpip 는 adbd 를 재시작시켜 relay 를 죽이므로(2026-06 실측) 포트가 이미 5555 면
#     건드리지 않고, 켤 때는 쿨다운 1회 + relay 재기동·검증을 동반한다.
#  v6 — 막힌 adb 서버 자가치유(2026-10-09, heal_adb_server 위 주석).
#  v7(2026-10-14) — 무선 디버깅 플래그는 이 맥이 5555 세션으로 붙어 있지 않을 때만 켠다. 상시로 켜면 폰이 공유기(BSSID)
#     마다 허용 창을 띄운다. 폰 t33a_boot.sh watchdog 은 prop 기준(5555 면 안 켬). v5 의 "플래그" 부분을 대체.
#  v8(2026-11-21) — 무선 디버깅 TLS 접속점 탐색에 시스템 Bonjour(dns-sd) 폴백(tls_endpoints 위 주석).

LOG=/tmp/t33a-tcpip.log
STATEDIR=/tmp
FAILS_FILE="$STATEDIR/t33a-tcpip.fails"
LOCK_PIDF="$STATEDIR/t33a-tcpip.pid"
LEVER_TS_FILE="$STATEDIR/t33a-tcpip.lever_ts"
ADB=/opt/homebrew/bin/adb
DNSSD=/usr/bin/dns-sd
DNSSD_BROWSE_SEC=3   # dns-sd 광고 수집 시간(초)
DNSSD_QUERY_SEC=2    # dns-sd 포트·주소 조회 시간(초)
PHONE_IP="${T33A_IP:-192.168.0.4}"   # 공유기 DHCP 예약 주소(2026-12-13). 예약이 사라지면 남의 것이 되므로 시리얼을 확인하고 쓴다(#16)
LAN_IP_FILE="${T33A_LAN_IP_FILE:-$HOME/.local/state/t33a-remapper/phone-lan-ip}"
PHONE_TS_IP="${T33A_TS_IP:-100.107.190.45}"   # 폰 Tailscale IP — 집·회사·테더링·LTE 어디서든 닿는 전역 경로 (2026-10-13)
HOTSPOT_SSID="${T33A_HOTSPOT_SSID:-The blade}" # 맥이 폰 핫스팟에 붙어 있으면 폰 = 기본 게이트웨이
PHONE_SERIAL="${T33A_SERIAL:-R3CXA0DKVVV}"
HB_REMOTE=/data/local/tmp/t33a.relay_hb
RELAY_SH=/sdcard/Download/t33a_relay.sh
STALE=90             # relay_hb 이 나이를 넘으면 relay 사망(초)
WORKER_STALE=150     # worker heartbeat 주기 60s → 2.5배 여유(초)
CONFIRM_WAIT=15      # 파괴적 조치 전 2차 확인 간격(초)
AWAY_BACKOFF=60      # 폰이 LAN 에 없을 때 대기(초)
LEVER_COOLDOWN=600   # tcpip 레버 재시도 최소 간격(초) — 실패해도 매 틱 relay 를 죽이지 않도록
LOG_MAX=2000000      # 로그 상한(바이트)
ADB_AGENT=com.ateam.t33a-adb-server
HEAL_TS_FILE="$STATEDIR/t33a-tcpip.heal_ts"
HEAL_COOLDOWN=300    # adb 서버 교체 최소 간격(초)

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$LOG"; }

# launchd 의 StandardOutPath 와 같은 파일이므로 inode 를 바꾸면 안 된다(fd 고아화).
rotate_log() {
    [ -f "$LOG" ] || return 0
    local sz; sz=$(stat -f %z "$LOG" 2>/dev/null || echo 0)
    [ "$sz" -gt "$LOG_MAX" ] || return 0
    tail -500 "$LOG" > "$LOG.tmp" 2>/dev/null && cat "$LOG.tmp" > "$LOG" && rm -f "$LOG.tmp"
    log "(로그 로테이션 — 이전 내용 잘림)"
}

notify() {  # $1=title $2=message
    local msg; msg=$(printf '%s' "$2" | tr -cd 'A-Za-z0-9 ().,:=?가-힣✅⚠️-')
    osascript -e "display notification \"$msg\" with title \"$1\" sound name \"${3:-Glass}\"" 2>/dev/null || true
}

# ── 단일 인스턴스 락 (수동 실행 + launchd 동시 구동 차단) ──
if [ -f "$LOCK_PIDF" ]; then
    OLD=$(cat "$LOCK_PIDF" 2>/dev/null)
    case "$OLD" in ''|*[!0-9]*) OLD=0 ;; esac
    if [ "$OLD" -gt 0 ] && ps -p "$OLD" -o command= 2>/dev/null | grep -q t33a-auto-tcpip; then
        log "이미 인스턴스 PID $OLD 가동 중 — 중복 실행 중단 (PID $$)"
        exit 0
    fi
fi
echo $$ > "$LOCK_PIDF"
trap 'rm -f "$LOCK_PIDF"' EXIT INT TERM

# ── FAILS 영속화 (launchd 재기동으로 백오프가 리셋되는 것 차단) ──
FAILS=$(cat "$FAILS_FILE" 2>/dev/null)
case "$FAILS" in ''|*[!0-9]*) FAILS=0 ;; esac
set_fails() { FAILS="$1"; echo "$FAILS" > "$FAILS_FILE"; }

# dns-sd 는 스스로 끝나지 않는다 — $1 초 뒤 죽이고 그동안의 출력을 돌려준다.
# 본문이 서브셸( )이라 trap 이 데몬의 락 정리 trap 을 덮지 않고, 데몬이 신호로 죽어도 dns-sd 를 남기지 않는다.
dnssd_run() (
    t="$1"; shift
    "$DNSSD" "$@" 2>/dev/null & p=$!
    trap 'kill "$p" 2>/dev/null; wait "$p" 2>/dev/null' EXIT
    trap 'exit 0' TERM INT
    sleep "$t"
)

# 무선 디버깅 TLS 접속점을 "주소:포트" 한 줄씩. adb 자체 탐색이 비면 시스템 Bonjour(dns-sd)로 찾는다.
# 2026-11-21 실측: 폰이 광고 중인데 adb 37.0.2(10-30 설치)의 `adb mdns services` 만 빈 목록 — 새로 띄운 서버도
# 같았다. 재부팅 뒤 5555 가 닫힌 폰을 맥이 영영 못 찾던 원인. dns-sd 경로는 인스턴스 이름의 시리얼로 이 폰만 고른다.
# adb 목록에 다른 기기 광고만 있어도 이 폰이 없으면 dns-sd 를 돈다. 주소 조회(-G)는 공인 IP 도 함께 내고 순서가
# 보장되지 않으므로(실측: LAN·공인 2줄) 사설·CGNAT(Tailscale) 대역만 전부 낸다 — 바깥으로 connect 하지 않는다.
tls_endpoints() {
    local raw inst hp host port ip
    raw=$("$ADB" mdns services 2>/dev/null | awk '/_adb-tls-connect/')
    [ -n "$raw" ] && printf '%s\n' "$raw" | awk '{print $3}'
    printf '%s\n' "$raw" | awk -v s="adb-$PHONE_SERIAL-" 'index($1,s)==1 {f=1} END {exit !f}' && return 0
    for inst in $(dnssd_run "$DNSSD_BROWSE_SEC" -B _adb-tls-connect._tcp local. \
                  | awk -v s="adb-$PHONE_SERIAL-" '$2=="Add" && index($NF,s)==1 {print $NF}' | sort -u); do
        hp=$(dnssd_run "$DNSSD_QUERY_SEC" -L "$inst" _adb-tls-connect._tcp local. \
             | sed -n 's/.* can be reached at \([^ ]*\):\([0-9][0-9]*\) .*/\1 \2/p' | head -1)
        host="${hp% *}"; port="${hp#* }"
        [ -n "$hp" ] && [ -n "$host" ] && [ -n "$port" ] || continue
        for ip in $(dnssd_run "$DNSSD_QUERY_SEC" -G v4 "$host" | awk '$2=="Add" {print $6}' \
                    | grep -E '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.)[0-9.]+$' | sort -u); do
            echo "$ip:$port"
        done
    done
}

# 접속한 기기의 시리얼. 막 붙은 Tailscale 중계 링크에선 첫 shell 이 빈 응답으로 끝나기도 한다(2026-11-21 09:19:14 실측:
# 직접 조회는 일치인데 "불일치"로 끊음) — 빈 응답이면 2초 간격으로 2번 더 묻는다. 끝내 비면 빈 문자열(=확인 실패).
# 값이 온 경우는 다시 묻지 않는다(다른 기기를 재시도로 통과시키지 않도록).
serial_of() {
    local s i
    for i in 1 2 3; do
        s=$("$ADB" -s "$1" shell getprop ro.serialno 2>/dev/null | tr -d '\r\n ')
        [ -n "$s" ] && { echo "$s"; return 0; }
        [ "$i" -lt 3 ] && sleep 2
    done
    echo ""
}

is_lan_ip() {
    [[ "$1" =~ ^(10\.[0-9]{1,3}|172\.(1[6-9]|2[0-9]|3[01])|192\.168)\.[0-9]{1,3}\.[0-9]{1,3}$ ]]
}

remember_lan_ip() (
    is_lan_ip "$1" || exit 0
    umask 077
    mkdir -p "$(dirname "$LAN_IP_FILE")" || exit 1
    tmp=$(mktemp "$LAN_IP_FILE.XXXXXX") || exit 1
    trap 'rm -f "$tmp"' EXIT
    printf '%s\n' "$1" > "$tmp" && mv -f "$tmp" "$LAN_IP_FILE"
)

# 학습 주소가 다른 기기 것으로 확인되면(시리얼 값이 와서 다름) 잊는다 — DHCP 가 그 주소를 남에게 줬다(#14).
# 무응답은 폰이 느린 것일 수 있어 잊지 않는다.
forget_lan_ip_if() {
    local f
    [ -r "$LAN_IP_FILE" ] && read -r f < "$LAN_IP_FILE" && [ "$f" = "$1" ] || return 0
    rm -f "$LAN_IP_FILE" && log "학습 LAN 주소 $1 은 이제 다른 기기 것 — 잊음"
}

# 낯선 주소 신원 판정(한 곳에서): 시리얼이 맞으면 0. 아니면 1 — 시리얼 불일치·새 연결의 무응답은 끊고,
# 이미 다른 프로세스가 붙여 둔 연결(already connected)의 무응답은 끊지 않는다(2026-12-13: 폰이 대용량 전송 중이라
# 느린 것이고, 끊으면 그 전송이 매번 죽는다). 남겨 둔 연결은 다음 주기 맨 앞 `adb devices` 루프에서 또 쓰일 수 있다 —
# 그 루프는 Tailscale 고정 주소만 시리얼 확인 없이 쓰고, 나머지(PHONE_IP·학습 주소·게이트웨이)는 재확인한다(#14·#16).
identity_ok() {
    local s; s=$(serial_of "$1")
    [ "$s" = "$PHONE_SERIAL" ] && return 0
    [ -n "$s" ] && forget_lan_ip_if "${1%%:*}"
    # 사설 LAN 주소는 DHCP 로 남의 기기에 돌아간다 — 거기 이미 붙어 있던 연결은 그 기기의 사용 중 세션이라 끊지 않는다(#14)
    if [ -n "$s" ] && is_lan_ip "${1%%:*}" && printf '%s' "$2" | grep -qi "already connected"; then
        log "후보 $1 는 다른 기기(시리얼 불일치)의 기존 연결 — 끊지 않음"
        return 1
    fi
    if [ -z "$s" ] && printf '%s' "$2" | grep -qi "already connected"; then
        log "후보 $1 신원 확인 응답 없음 — 기존 연결(다른 작업 사용 중)이라 끊지 않음, 다음 주기 재시도"
        return 1
    fi
    if [ -z "$s" ]; then log "후보 $1 신원 확인 응답 없음(3회) — 연결 해제, 다음 주기 재시도"
    else log "후보 $1 는 시리얼 불일치 — 연결 해제"; fi
    "$ADB" disconnect "$1" >/dev/null 2>&1
    return 1
}

# 연결된 폰 주소를 표준출력으로. 없으면 빈 문자열. 필요하면 직접 붙으러 간다.
ensure_device() {
    local d tls cand ipre s learned=""
    ipre=$(printf '%s' "$PHONE_IP" | sed 's/\./\\./g')   # 리터럴 dot 이스케이프

    # 후보 IP: 알려진 LAN IP → Tailscale IP → (맥이 핫스팟에 붙어 있으면) 기본 게이트웨이. 2026-10-13: 전역 도달.
    local cands="$PHONE_IP $PHONE_TS_IP" gw
    # ensure_device는 명령 치환에서 호출된다. 확인한 DHCP 주소는 다음 주기를 위해 파일에 보존한다.
    if [ -r "$LAN_IP_FILE" ] && read -r learned < "$LAN_IP_FILE" && is_lan_ip "$learned" && [ "$learned" != "$PHONE_IP" ]; then
        cands="$learned $cands"
    else
        learned=""
    fi
    if networksetup -getairportnetwork en0 2>/dev/null | grep -qF "$HOTSPOT_SSID" \
       || route -n get default 2>/dev/null | awk '/gateway/{print $2}' | grep -qE '^10\.'; then
        gw=$(route -n get default 2>/dev/null | awk '/gateway/{print $2}')
        [ -n "$gw" ] && cands="$cands $gw"
    fi
    for cand in $cands; do
        ipre=$(printf '%s' "$cand" | sed 's/\./\\./g')
        d=$("$ADB" devices 2>/dev/null | awk -v ip="$ipre" '$2=="device" && $1 ~ "^"ip":" {print $1}' | head -1)
        # LAN 주소(PHONE_IP·학습 주소·게이트웨이)는 남의 기기 연결일 수 있어 시리얼 재확인(#14·#16). Tailscale 주소는 폰에 고정
        if [ -n "$d" ] && [ "$cand" != "$PHONE_TS_IP" ]; then
            s=$(serial_of "$d")
            if [ "$s" != "$PHONE_SERIAL" ]; then
                [ -n "$s" ] && forget_lan_ip_if "$cand"
                continue
            fi
        fi
        [ -n "$d" ] && { echo "$d"; return 0; }
    done
    for cand in $cands; do
        local cout
        cout=$("$ADB" connect "$cand:5555" 2>&1)
        if printf '%s' "$cout" | grep -qiE "^connected|already connected"; then
            # 어느 주소든 시리얼로 신원 확인 — 남의 기기에 쓰기 금지(리뷰 H4, 2026-10-13 · PHONE_IP 는 #16)
            identity_ok "$cand:5555" "$cout" || continue
            [ "$cand" = "$PHONE_IP" ] || log "후보 경로로 접속: $cand:5555 (LAN $PHONE_IP 대신, 시리얼 확인)"
            echo "$cand:5555"; return 0
        fi
    done
    ipre=$(printf '%s' "$PHONE_IP" | sed 's/\./\\./g')

    # 무선디버깅 TLS 포트 능동 조회 — 알려진 IP 를 먼저, 어느 주소든 시리얼로 신원 확인(DHCP 대비)
    local eps tout; eps=$(tls_endpoints)
    tls=$(printf '%s\n' "$eps" | awk -v ip="$ipre" '$1 ~ "^"ip":" {print $1}' | head -1)
    if [ -n "$tls" ]; then
        tout=$("$ADB" connect "$tls" 2>&1)
        printf '%s' "$tout" | grep -qiE "^connected|already connected" && identity_ok "$tls" "$tout" && { echo "$tls"; return 0; }
    fi
    for cand in $eps; do
        [ "$cand" = "$tls" ] && continue   # 바로 위에서 이미 시도함
        tout=$("$ADB" connect "$cand" 2>&1)
        printf '%s' "$tout" | grep -qiE "^connected|already connected" || continue
        identity_ok "$cand" "$tout" || continue
        if [ "${cand%%:*}" = "${learned:-$PHONE_IP}" ]; then log "무선디버깅 포트로 재접속: $cand"
        else log "IP 변경 감지 — 시리얼로 재발견: $cand (기존 ${learned:-$PHONE_IP})"; fi
        remember_lan_ip "${cand%%:*}" || log "시리얼 확인한 LAN 주소를 저장하지 못함: ${cand%%:*}"
        echo "$cand"; return 0
    done
    echo ""
}

# 폰 상태 1회 왕복 수집 → "AGE=<n> WHB=<n> REMAP=<개수> RELAY=<0|1> PORT=<n> ST=<status> OK=1"
# RELAY 는 pid 존재만이 아니라 cmdline 까지 대조한다(PID 재사용 오탐 차단).
probe() {
    "$ADB" -s "$1" shell 'NOW=$(date +%s); HB=$(stat -c %Y /data/local/tmp/t33a.relay_hb 2>/dev/null || echo 0); WH=$(stat -c %Y /data/local/tmp/t33a.heartbeat 2>/dev/null || echo 0); RP=$(cat /data/local/tmp/t33a_relay.pid 2>/dev/null); [ -z "$RP" ] && RP=0; case "$RP" in *[!0-9]*) RP=0 ;; esac; RELAY=0; if [ "$RP" -gt 0 ] && [ -d /proc/$RP ]; then tr "\0" " " < /proc/$RP/cmdline 2>/dev/null | grep -q t33a_relay && RELAY=1; fi; echo "AGE=$((NOW-HB)) WHB=$((NOW-WH)) REMAP=$(pidof t33a_remap | wc -w) RELAY=$RELAY PORT=$(getprop service.adb.tcp.port) WIFI=$(settings get global adb_wifi_enabled 2>/dev/null | tr -cd "0-9") ST=$(cat /data/local/tmp/t33a.status 2>/dev/null | tr -cd "A-Za-z:_") OK=1"' 2>/dev/null | tr -d '\r'
}

# adb tcpip 직후 adbd 가 다시 뜨는 동안 시리얼 응답이 비면 ensure_device 가 빈 값을 낸다 — 그대로 두면 끊긴 옛 주소로
# probe 해 "복구 실패" 알림이 한 번 잘못 뜬다(#16). 3초 간격으로 3번까지 다시 찾는다. 끝내 없으면 rc=1(옛 값 유지).
refind_device() {
    local nd i
    for i in 1 2 3; do
        nd=$(ensure_device)
        [ -n "$nd" ] && { echo "$nd"; return 0; }
        [ "$i" -lt 3 ] && sleep 3
    done
    return 1
}

# 붙어 있는 동안 레버를 켜 둔다. 건강할 때 호출한다 — 고장난 뒤가 아니라.
# ① adb_wifi_enabled(무선 디버깅): 이 맥이 5555 세션으로 붙어 있지 않을 때(재부팅 뒤 5555 닫힘·TLS 로만 붙음)만 켠다
#    (2026-10-14 의장 결정, v7). 폰 relay는 지정 Wi-Fi에서 자동 켜기만 하며, 종료는 Android와 사용자 설정에 맡긴다.
#    폰은 무선 디버깅 허용을 공유기(BSSID)마다 따로 묻는다 — 상시로 켜 두면 회사처럼 공유기가 많은 망에서
#    처음 붙는 공유기마다 "이 네트워크에서 허용?" 창이 뜬다(10-14 11:04 WifiDebuggingActivity 실측).
#    맥→폰 접속은 5555(LAN·Tailscale)로 하고, 5555 는 Wi-Fi 가 끊겨도 Tailscale 로 살아 있다(같은 날 실측).
# ② service.adb.tcp.port=5555: 켜는 행위가 adbd 를 재시작시켜 relay 를 죽인다.
#    그래서 이미 5555 면 절대 건드리지 않고, 켤 때는 relay 재기동까지 책임진다.
keep_levers() {
    local dev="$1" p="$2" wifi port now last nd i pp
    wifi=$(field "$p" WIFI); port=$(field "$p" PORT)

    # 이 맥이 실제로 5555 세션으로 붙어 있을 때만 무선 디버깅을 놓는다. TLS(mDNS)로만 붙은 동안엔 prop 이 5555 여도
    # 플래그를 유지한다(PR #3 적대 리뷰 MEDIUM). 단 연결이 끊긴 뒤엔 이 함수가 돌지 않으므로 효과는 "붙어 있는 동안"
    # 에 한정된다 — 폰 주소 이동 + Tailscale 부재는 수용한 한계(README).
    # 이 가드는 IP 이동 뒤 재발견을 보장하지 않는다 — 보장 수단은 Tailscale·DHCP 예약뿐(PR #3 리뷰 LOW).
    case "$dev" in *:5555) [ "$port" = "5555" ] && return 0 ;; esac

    if [ "$wifi" != "1" ]; then
        "$ADB" -s "$dev" shell "settings put global adb_wifi_enabled 1" >/dev/null 2>&1
        log "[$dev] 5555 세션 아님/닫힘(port=${port:-빈값}) + 무선 디버깅 꺼져 있었음(=${wifi:-빈값}) → 켬"
    fi

    [ "$port" = "5555" ] && return 0

    now=$(date +%s)
    last=$(cat "$LEVER_TS_FILE" 2>/dev/null)
    case "$last" in ''|*[!0-9]*) last=0 ;; esac
    [ $((now - last)) -lt "$LEVER_COOLDOWN" ] && return 0
    echo "$now" > "$LEVER_TS_FILE"

    log "[$dev] 정상이지만 tcp port=${port:-빈값} → 자력복구용 5555 활성화"
    "$ADB" -s "$dev" tcpip 5555 >/dev/null 2>&1
    sleep 5
    "$ADB" connect "$PHONE_IP:5555" >/dev/null 2>&1
    nd=$(refind_device) && dev="$nd"

    # adbd 재시작이 relay 를 죽였는지 *확인하고* 대응한다. 무조건 재기동하면
    # "tcpip 는 항상 relay 를 죽인다"는 전제가 어긋나는 날 멀쩡한 relay 를
    # 매번 한 번 더 죽였다 살리게 된다. 아래 복구 분기와 같은 형태로 맞춘다.
    pp=$(probe "$dev")
    if assess "$pp"; then
        log "[$dev] ✅ 5555 활성, relay 무사 ($pp)"
        return 0
    fi
    if [ "$(field "$pp" RELAY)" = "1" ]; then
        log "[$dev] 5555 활성 후 relay 생존(cmdline 확인) — remap 만 kill, 온디바이스 워치독에 위임"
        "$ADB" -s "$dev" shell "pkill -x t33a_remap" >/dev/null 2>&1
    else
        log "[$dev] 5555 활성으로 relay 사망 — 직접 재기동"
        "$ADB" -s "$dev" shell "pkill -x t33a_remap 2>/dev/null; rm -f $HB_REMOTE; setsid /system/bin/sh $RELAY_SH < /dev/null > /dev/null 2>&1 &" >/dev/null 2>&1
    fi

    for i in $(seq 1 20); do
        sleep 3
        pp=$(probe "$dev")
        if assess "$pp"; then log "[$dev] ✅ 5555 활성 + relay 복구 ($pp)"; return 0; fi
    done
    log "[$dev] ⚠️ 5555 는 켰으나 relay 미복구 — 다음 사이클 복구 분기에 위임"
}

# v6 — 막힌 adb 서버 자가치유 (2026-10-09). 폰 5555 는 nc 로 열리는데 adb 만
# "No route to host" 인 상태로 4일 방치됐다: 셸에서 데몬화돼 뜬 adb 서버가 LAN 에 못 나감.
# launchd 소유 서버(com.ateam.t33a-adb-server, nodaemon)는 붙는다(실측). 그래서
# 포트는 열렸는데 못 붙고 + 5037 리스너가 그 에이전트가 아니면 → 갈아끼운다.
# 0=교체함(재시도 가치 있음), 1=해당 없음.
agent_pid() {  # launchd 에이전트 서버 PID. 미로드면 rc=1, 로드됐지만 스로틀 대기면 빈값.
    local out
    out=$(launchctl print "gui/$(id -u)/$ADB_AGENT" 2>/dev/null) || return 1
    echo "$out" | sed -n 's/^[[:space:]]*pid = \([0-9]*\)$/\1/p' | head -1
}

heal_adb_server() {
    local now last lpid apid i
    nc -z -G 2 "$PHONE_IP" 5555 >/dev/null 2>&1 || return 1        # 폰이 정말 없음
    # adb 가 그 주소에 붙어 있으면 막힌 서버가 아니다 — 신원 확인에 무응답(대용량 전송 중)이거나 남의 기기라 안 쓴 것(#16).
    # 여기서 kill-server 하면 그 전송이 끊긴다.
    # 학습 주소(DHCP 로 옮겨 간 폰)·무선 디버깅 mDNS 이름(adb-<시리얼>-…)으로 붙은 연결도 같다 — 그쪽 전송도 끊지 않는다
    local learned=""
    { [ -r "$LAN_IP_FILE" ] && read -r learned < "$LAN_IP_FILE" && is_lan_ip "$learned"; } || learned=""
    "$ADB" devices 2>/dev/null | awk -v ip="$PHONE_IP:" -v lip="${learned:+$learned:}" -v mdns="adb-$PHONE_SERIAL-" \
        '$2=="device" && (index($1,ip)==1 || (lip!="" && index($1,lip)==1) || index($1,mdns)==1) {f=1} END {exit !f}' && return 1
    # 에이전트가 없으면 교체할 대상이 없다 — kill-server 는 공용 서버만 죽이고
    # 같은 막힌 형태로 되살아난다(리뷰 HIGH). 미설치 상태에선 아무것도 안 한다.
    if ! apid=$(agent_pid); then
        [ "${HEAL_WARNED:-0}" = 1 ] || log "5555 열림인데 adb 미접속 — $ADB_AGENT 미설치라 서버 교체 보류 (scripts/install-mac-agents.sh)"
        HEAL_WARNED=1
        return 1
    fi
    lpid=$(lsof -nP -iTCP:5037 -sTCP:LISTEN -t 2>/dev/null | head -1)
    [ -n "$apid" ] && [ "$lpid" = "$apid" ] && return 1             # 이미 정상 서버 — 원인 다른 데
    now=$(date +%s)
    last=$(cat "$HEAL_TS_FILE" 2>/dev/null)
    case "$last" in ''|*[!0-9]*) last=0 ;; esac
    [ $((now - last)) -lt "$HEAL_COOLDOWN" ] && return 1
    echo "$now" > "$HEAL_TS_FILE"
    log "5555 열림인데 adb 미접속 — 5037 리스너(${lpid:-없음})≠launchd 서버(${apid:-없음}) → 교체"
    "$ADB" kill-server >/dev/null 2>&1
    launchctl kickstart -k "gui/$(id -u)/$ADB_AGENT" >/dev/null 2>&1
    # 에이전트가 5037 을 잡기 전에 adb 클라이언트를 부르면 그 클라이언트가 막힌
    # 형태의 서버를 다시 띄운다(리뷰 MEDIUM 레이스) — 잡을 때까지 adb 호출 금지.
    for i in $(seq 1 15); do
        sleep 1
        apid=$(agent_pid); lpid=$(lsof -nP -iTCP:5037 -sTCP:LISTEN -t 2>/dev/null | head -1)
        [ -n "$apid" ] && [ "$lpid" = "$apid" ] && { log "adb 서버 교체 완료 (launchd PID $apid)"; return 0; }
    done
    log "⚠️ adb 서버 교체 후 15s 내 에이전트 리스너 미확인 (listener=${lpid:-없음} agent=${apid:-없음})"
    return 0
}

field() { echo "$1" | tr ' ' '\n' | sed -n "s/^$2=//p" | head -1; }

# 0=건강, 1=죽음/이상, 2=판정불가(통신 실패)
assess() {
    local p="$1" age whb remap st
    echo "$p" | grep -q "OK=1" || return 2
    age=$(field "$p" AGE); whb=$(field "$p" WHB); remap=$(field "$p" REMAP); st=$(field "$p" ST)
    case "$age$whb$remap" in ''|*[!0-9]*) return 2 ;; esac
    [ "$age" -lt "$STALE" ] || return 1              # relay 살아있나
    [ "$remap" -ge 2 ] || return 1                   # supervisor+worker 둘 다
    [ "$whb" -lt "$WORKER_STALE" ] || return 1       # worker 가 실제로 돌고 있나
    [ "$st" = "restarting" ] && return 1             # 재시작 고착 = 크래시루프 의심
    return 0
}

log "=== t33a-auto-tcpip v8 started (PID $$, 이월 FAILS=$FAILS) ==="
STATE=unknown   # alive | dead | away

while true; do
    if   [ "$FAILS" -ge 20 ]; then sleep 300
    elif [ "$FAILS" -ge 5  ]; then sleep 60
    else sleep 15
    fi
    rotate_log

    DEV=$(ensure_device)
    if [ -z "$DEV" ] && heal_adb_server; then
        DEV=$(ensure_device)
    fi
    if [ -z "$DEV" ]; then
        [ "$STATE" != "away" ] && log "폰 접속 불가 — 같은 LAN 에 없거나 무선디버깅 OFF (대기)"
        STATE=away
        sleep "$AWAY_BACKOFF"
        continue
    fi

    P=$(probe "$DEV"); assess "$P"; VERDICT=$?
    if [ "$VERDICT" = "0" ]; then
        [ "$STATE" != "alive" ] && log "[$DEV] 정상 ($P)"
        STATE=alive
        [ "$FAILS" -gt 0 ] && set_fails $((FAILS-1))   # 리셋이 아니라 감쇠(플래핑 대비)
        keep_levers "$DEV" "$P"
        continue
    fi

    # ── 2차 확인: adb 단발 실패/순단으로 멀쩡한 remap 을 죽이지 않는다 ──
    sleep "$CONFIRM_WAIT"
    P=$(probe "$DEV"); assess "$P"; VERDICT2=$?
    if [ "$VERDICT2" = "0" ]; then
        log "[$DEV] 1차 이상 → 2차 정상, 일시적 오류로 판단 (FAILS 유지 $FAILS)"
        STATE=alive
        continue
    fi
    if [ "$VERDICT2" = "2" ]; then
        set_fails $((FAILS+1))
        log "[$DEV] 폰 응답 없음(판정불가) — 파괴적 조치 보류 (연속 $FAILS)"
        continue
    fi

    # ── 복구 (2회 연속 이상 확인됨) ──
    set_fails $((FAILS+1))
    log "[$DEV] 이상 확정 ($P, 연속 $FAILS) — 복구 시작"

    PORT=$(field "$P" PORT)
    if [ "$PORT" != "5555" ]; then
        log "[$DEV] tcp port=$PORT → adb tcpip 5555"
        log "[$DEV] 결과: $("$ADB" -s "$DEV" tcpip 5555 2>&1)"
        sleep 5
        "$ADB" connect "$PHONE_IP:5555" >/dev/null 2>&1
        NEW=$(refind_device) && DEV="$NEW"
        P=$(probe "$DEV")
    fi

    if [ "$(field "$P" RELAY)" = "1" ]; then
        log "[$DEV] 폰 relay 생존(cmdline 확인) — remap 만 kill 하고 온디바이스 워치독에 위임"
        "$ADB" -s "$DEV" shell "pkill -x t33a_remap" >/dev/null 2>&1
    else
        log "[$DEV] 폰 relay 사망 — relay 직접 재기동"
        "$ADB" -s "$DEV" shell "pkill -x t33a_remap 2>/dev/null; rm -f $HB_REMOTE; setsid /system/bin/sh $RELAY_SH < /dev/null > /dev/null 2>&1 &" >/dev/null 2>&1
    fi

    RECOVERED=0
    for i in $(seq 1 20); do
        sleep 3
        P=$(probe "$DEV")
        if assess "$P"; then RECOVERED=1; break; fi
    done

    if [ "$RECOVERED" = "1" ]; then
        STATUS=$(field "$P" ST)
        log "[$DEV] ✅ 복구 확인 ($P)"
        [ "$STATE" != "alive" ] && notify "T33A 복구됨" "리매핑 동작 중 (status=${STATUS:-?})" "Glass"
        STATE=alive
        set_fails $((FAILS/2))     # 리셋이 아니라 절반 — 반복 복구는 이상 신호다
    else
        log "[$DEV] ⚠️ 복구 실패 (연속 $FAILS) — 폰 T33A 위젯 1회 탭 필요"
        if [ "$FAILS" = "1" ] || [ $((FAILS % 5)) = 0 ]; then
            notify "T33A 복구 실패" "relay 미복구(연속 $FAILS). 폰 위젯 1회 탭 필요." "Basso"
        fi
        STATE=dead
    fi
done
