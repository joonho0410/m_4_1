#!/bin/bash
# =============================================================================
# monitor.sh - Agent 시스템 상태 수집 및 로깅
#   위치   : $AGENT_HOME/bin/monitor.sh  (agent-dev:agent-core, 750)
#   실행   : agent-admin crontab, 매분
#   종료코드: 0 정상 / 1 Health Check 실패(프로세스 또는 포트) 또는 로그 기록 실패
# =============================================================================
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C

# ---- 설정 (환경 변수 우선, 없으면 기본값) -----------------------------------
AGENT_HOME="${AGENT_HOME:-/home/agent-admin/agent-app}"
AGENT_PORT="${AGENT_PORT:-15034}"
AGENT_LOG_DIR="${AGENT_LOG_DIR:-/var/log/agent-app}"
APP_PROCESS="${APP_PROCESS:-agent-app-linux}"   # 제공 앱 실행 파일명(패턴)

LOG_FILE="${AGENT_LOG_DIR}/monitor.log"
LOG_MAX_BYTES=$((10 * 1024 * 1024))   # 10MB
LOG_MAX_FILES=10                       # monitor.log + monitor.log.1 ~ .9

CPU_LIMIT=20
MEM_LIMIT=10
DISK_LIMIT=80

now() { date '+%Y-%m-%d %H:%M:%S'; }

# Health Check 실패는 로그에도 남겨서 장애 시점을 추적할 수 있게 한다.
fail() {
    echo "[ERROR] $*"
    [[ -w "$AGENT_LOG_DIR" ]] && echo "[$(now)] [ERROR] $*" >> "$LOG_FILE"
    exit 1
}

# float 비교: gt 25.3 20 -> true
gt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a > b) }'; }

# ---- 로그 회전: 10MB 초과 시 monitor.log -> .1 -> ... -> .9 (최대 10개) -------
rotate_log() {
    [[ -f "$LOG_FILE" ]] || return 0
    local size
    size=$(stat -c %s "$LOG_FILE")
    (( size >= LOG_MAX_BYTES )) || return 0

    local i last=$((LOG_MAX_FILES - 1))
    rm -f "${LOG_FILE}.${last}"
    for (( i = last - 1; i >= 1; i-- )); do
        [[ -f "${LOG_FILE}.${i}" ]] && mv -f "${LOG_FILE}.${i}" "${LOG_FILE}.$((i + 1))"
    done
    mv -f "$LOG_FILE" "${LOG_FILE}.1"
    echo "[INFO] Log rotated: ${LOG_FILE} (${size} bytes)"
}

# ---- 자원 수집 ---------------------------------------------------------------
# CPU: /proc/stat 을 1초 간격으로 두 번 읽어 (busy 증가분 / 전체 증가분)
cpu_usage() {
    local u1 n1 s1 i1 w1 q1 sq1 st1 u2 n2 s2 i2 w2 q2 sq2 st2
    read -r _ u1 n1 s1 i1 w1 q1 sq1 st1 _ < /proc/stat
    sleep 1
    read -r _ u2 n2 s2 i2 w2 q2 sq2 st2 _ < /proc/stat
    local idle=$(( (i2 + w2) - (i1 + w1) ))
    local total=$(( (u2+n2+s2+i2+w2+q2+sq2+st2) - (u1+n1+s1+i1+w1+q1+sq1+st1) ))
    awk -v i="$idle" -v t="$total" 'BEGIN { printf "%.1f", (t > 0) ? (t - i) * 100 / t : 0 }'
}

# MEM: (MemTotal - MemAvailable) / MemTotal
mem_usage() {
    awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2}
         END { printf "%.1f", (t > 0) ? (t - a) * 100 / t : 0 }' /proc/meminfo
}

# DISK: Root(/) 파티션 Used%
disk_usage() {
    df -P / | awk 'NR == 2 { gsub("%", "", $5); print $5 }'
}

# ---- 앱 프로세스 탐색 --------------------------------------------------------
# 'pgrep -f 패턴' 만 쓰면 패턴 문자열이 인자로 들어간 다른 프로세스(호출 셸 등)도
# 매칭된다. 그래서 실행 파일 토큰(argv[0], 'python3 app.py' 형태면 argv[1])의
# basename 이 APP_PROCESS 로 시작하는 프로세스만 인정한다.
# PyInstaller 앱은 부모/자식 2개로 뜨므로 가장 먼저 시작된 PID 를 대표값으로 쓴다.
find_app_pid() {
    local pid arg0 arg1
    while read -r pid; do
        arg0="" arg1=""
        # 목록 생성 후 이미 종료된 PID(ps 자신 등)는 조용히 건너뛴다
        { IFS= read -r -d '' arg0; IFS= read -r -d '' arg1; } 2>/dev/null < "/proc/${pid}/cmdline" || [[ -n "$arg0" ]] || continue
        if [[ "${arg0##*/}" == "${APP_PROCESS}"* || "${arg1##*/}" == "${APP_PROCESS}"* ]]; then
            echo "$pid"
            return 0
        fi
    done < <(ps -eo pid= --sort=start_time)
    return 1
}

# ---- 방화벽 상태 (경고만) ----------------------------------------------------
firewall_active() {
    local out
    # 1순위: 실제 런타임 상태 (sudoers 에서 'ufw status' 만 허용)
    if out=$(sudo -n /usr/sbin/ufw status 2>/dev/null); then
        grep -q '^Status: active' <<< "$out"
        return
    fi
    # 2순위: 권한이 없으면 설정 파일로 판단
    grep -qs '^ENABLED=yes' /etc/ufw/ufw.conf
}

# =============================================================================
echo "====== SYSTEM MONITOR RESULT ======"
echo
echo "[HEALTH CHECK]"

printf "Checking process '%s'... " "$APP_PROCESS"
if ! APP_PID=$(find_app_pid); then
    echo "[FAIL]"
    fail "Process '${APP_PROCESS}' is not running"
fi
echo "[OK] (PID: ${APP_PID})"

printf "Checking port %s... " "$AGENT_PORT"
if ! ss -Htln "sport = :${AGENT_PORT}" | grep -q LISTEN; then
    echo "[FAIL]"
    fail "TCP port ${AGENT_PORT} is not in LISTEN state"
fi
echo "[OK]"

printf "Checking firewall (ufw)... "
FW_WARN=""
if firewall_active; then
    echo "[OK] active"
else
    echo "[WARN] inactive"
    FW_WARN="[WARNING] Firewall (ufw) is inactive"
fi

echo
echo "[RESOURCE MONITORING]"
CPU=$(cpu_usage)
MEM=$(mem_usage)
DISK=$(disk_usage)
printf "CPU Usage : %s%%\n" "$CPU"
printf "MEM Usage : %s%%\n" "$MEM"
printf "DISK Used : %s%%\n" "$DISK"

echo
WARN_CNT=0
[[ -n "$FW_WARN" ]] && { echo "$FW_WARN"; ((WARN_CNT++)); }
gt "$CPU"  "$CPU_LIMIT"  && { echo "[WARNING] CPU threshold exceeded (${CPU}% > ${CPU_LIMIT}%)";        ((WARN_CNT++)); }
gt "$MEM"  "$MEM_LIMIT"  && { echo "[WARNING] MEM threshold exceeded (${MEM}% > ${MEM_LIMIT}%)";        ((WARN_CNT++)); }
gt "$DISK" "$DISK_LIMIT" && { echo "[WARNING] DISK threshold exceeded (${DISK}% > ${DISK_LIMIT}%)";     ((WARN_CNT++)); }
(( WARN_CNT == 0 )) && echo "[INFO] No warnings"

# ---- 로그 기록 ---------------------------------------------------------------
echo
if [[ ! -d "$AGENT_LOG_DIR" || ! -w "$AGENT_LOG_DIR" ]]; then
    echo "[ERROR] Log directory not writable: ${AGENT_LOG_DIR}" >&2
    exit 1
fi
rotate_log
echo "[$(now)] PID:${APP_PID} CPU:${CPU}% MEM:${MEM}% DISK_USED:${DISK}%" >> "$LOG_FILE" \
    || { echo "[ERROR] Failed to write ${LOG_FILE}" >&2; exit 1; }
echo "[INFO] Log appended: ${LOG_FILE}"
exit 0
