# m_4_1 — 리눅스 서버 보안·권한 설정과 관제 자동화

다중 사용자 권한(그룹·ACL), SSH/방화벽 보안, 제공 앱 실행 환경 구성, `monitor.sh` 관제 스크립트와 cron 자동 실행을 Ubuntu 22.04에서 구현한 과제입니다.

| 파일 | 내용 |
|---|---|
| [`docs/수행내역서.md`](docs/수행내역서.md) | **요구사항 수행 내역서**: 설정/명령어 기록, 필수 증거 자료, 설계 설명 |
| [`bin/monitor.sh`](bin/monitor.sh) | 시스템 상태 수집 및 로깅 스크립트 (→ `$AGENT_HOME/bin/monitor.sh`) |
| [`setup/provision.sh`](setup/provision.sh) | SSH·UFW·계정/그룹·디렉토리/ACL·환경 변수·키 파일 구성 (root 1회 실행) |
| [`setup/agent-admin.crontab`](setup/agent-admin.crontab) | agent-admin crontab (매분 monitor.sh) |

## 재현 방법
```bash
# 1) Ubuntu 22.04 환경 (예: Docker. UFW 사용을 위해 --privileged 필요)
docker run -d --privileged --name agent-server ubuntu:22.04 sleep infinity
docker exec agent-server bash -c 'apt-get update && apt-get install -y openssh-server ufw cron acl iproute2 procps sudo'

# 2) 서버 구성
docker cp setup/provision.sh agent-server:/root/ && docker exec agent-server bash /root/provision.sh

# 3) 앱 배치(과제 제공 바이너리, 이 저장소에는 포함하지 않음) 후 agent-admin 으로 실행
# 4) monitor.sh 를 agent-dev 로 $AGENT_HOME/bin 에 배치(750), cron 데몬 실행 후 crontab 등록
```
자세한 절차와 실행 결과는 [수행 내역서](docs/수행내역서.md)를 보세요.
