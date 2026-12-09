#!/bin/bash
# =============================================================================
# provision.sh - Agent 서버 초기 구성 스크립트 (root 로 1회 실행)
#   1) SSH 보안 설정   2) 방화벽(UFW)   3) 계정/그룹
#   4) 디렉토리/권한(ACL)   5) 환경 변수   6) 키 파일   7) sudoers(ufw status 전용)
# 대상: Ubuntu 22.04 LTS
# =============================================================================
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "[ERROR] root 로 실행하세요." >&2; exit 1; }

AGENT_HOME=/home/agent-admin/agent-app
AGENT_PORT=15034
SSH_PORT=20022
LOG_DIR=/var/log/agent-app

step() { printf '\n==== %s ====\n' "$*"; }

# -----------------------------------------------------------------------------
step "1. SSH: 포트 ${SSH_PORT}, Root 원격 로그인 차단"
SSHD=/etc/ssh/sshd_config
cp -n "$SSHD" "${SSHD}.orig"
sed -i -E "s/^#?Port .*/Port ${SSH_PORT}/"                    "$SSHD"
sed -i -E "s/^#?PermitRootLogin .*/PermitRootLogin no/"       "$SSHD"
grep -q "^Port ${SSH_PORT}"      "$SSHD" || echo "Port ${SSH_PORT}"     >> "$SSHD"
grep -q "^PermitRootLogin no"    "$SSHD" || echo "PermitRootLogin no"   >> "$SSHD"
mkdir -p /run/sshd
sshd -t                                   # 문법 검사
if pgrep -x sshd >/dev/null; then pkill -HUP -x sshd; else /usr/sbin/sshd; fi

# -----------------------------------------------------------------------------
step "2. 방화벽(UFW): 20022/tcp, 15034/tcp 만 인바운드 허용"
ufw --force reset >/dev/null
ufw default deny incoming
ufw default allow outgoing
ufw allow ${SSH_PORT}/tcp comment 'SSH'
ufw allow ${AGENT_PORT}/tcp comment 'AGENT APP'
ufw --force enable

# -----------------------------------------------------------------------------
step "3. 계정/그룹"
for g in agent-common agent-core; do
    getent group "$g" >/dev/null || groupadd "$g"
done
for u in agent-admin agent-dev agent-test; do
    id "$u" &>/dev/null || useradd -m -s /bin/bash "$u"
done
usermod -aG agent-common,agent-core agent-admin
usermod -aG agent-common,agent-core agent-dev
usermod -aG agent-common            agent-test

# -----------------------------------------------------------------------------
step "4. 디렉토리 구조 및 권한(ACL)"
# agent-admin 홈은 750 유지. 다른 계정은 '통과(x)'만 허용해서 AGENT_HOME 까지 도달.
chmod 750 /home/agent-admin
setfacl -m g:agent-common:--x /home/agent-admin

# $AGENT_HOME : 협업 루트 (agent-common 읽기/통과)
install -d -o agent-admin -g agent-common -m 2750 "$AGENT_HOME"

# upload_files : agent-common R/W (공유 디렉토리)
install -d -o agent-admin -g agent-common -m 2770 "$AGENT_HOME/upload_files"
setfacl -m  g:agent-common:rwx,o::--- "$AGENT_HOME/upload_files"
setfacl -dm g:agent-common:rwx,o::--- "$AGENT_HOME/upload_files"

# api_keys : agent-core ONLY R/W (보안 디렉토리)
install -d -o agent-admin -g agent-core -m 2770 "$AGENT_HOME/api_keys"
setfacl -m  g:agent-core:rwx,o::--- "$AGENT_HOME/api_keys"
setfacl -dm g:agent-core:rwx,o::--- "$AGENT_HOME/api_keys"

# /var/log/agent-app : agent-core ONLY R/W
install -d -o agent-admin -g agent-core -m 2770 "$LOG_DIR"
setfacl -m  g:agent-core:rwx,o::--- "$LOG_DIR"
setfacl -dm g:agent-core:rwx,o::--- "$LOG_DIR"

# bin : monitor.sh 위치 (작성자 agent-dev, 실행 그룹 agent-core)
install -d -o agent-dev -g agent-core -m 2750 "$AGENT_HOME/bin"

# -----------------------------------------------------------------------------
step "5. 환경 변수 (/etc/profile.d/agent-app.sh, 로그인 셸 공통)"
cat > /etc/profile.d/agent-app.sh <<EOF
# Agent App runtime environment
export AGENT_HOME=${AGENT_HOME}
export AGENT_PORT=${AGENT_PORT}
export AGENT_UPLOAD_DIR=\$AGENT_HOME/upload_files
# NOTE: 과제 문서는 '.../api_keys/t_secret.key'(파일) 로 안내하지만, 제공 앱은
#       AGENT_KEY_PATH 를 '키 디렉토리'로 검증한다 (Expected: $AGENT_HOME/api_keys).
export AGENT_KEY_PATH=\$AGENT_HOME/api_keys
export AGENT_LOG_DIR=${LOG_DIR}
EOF
chmod 644 /etc/profile.d/agent-app.sh

# -----------------------------------------------------------------------------
step "6. 키 파일"
KEY="$AGENT_HOME/api_keys/t_secret.key"
printf 'agent_api_key_test\n' > "$KEY"
chown agent-admin:agent-core "$KEY"
chmod 660 "$KEY"
# 제공 앱은 '<AGENT_KEY_PATH>/secret.key' 를 읽으므로 과제 명세 파일로 링크한다.
ln -sfn t_secret.key "$AGENT_HOME/api_keys/secret.key"
chown -h agent-admin:agent-core "$AGENT_HOME/api_keys/secret.key"

# -----------------------------------------------------------------------------
step "7. sudoers: agent-core 는 'ufw status' 만 비밀번호 없이 실행 가능"
cat > /etc/sudoers.d/agent-monitor <<'EOF'
%agent-core ALL=(root) NOPASSWD: /usr/sbin/ufw status
EOF
chmod 440 /etc/sudoers.d/agent-monitor
visudo -cf /etc/sudoers.d/agent-monitor

step "완료"
