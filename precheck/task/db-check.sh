#!/bin/sh
# 사전 점검 배치 컨테이너 1: 중앙 DB 접속 확인(postgres 이미지의 psql).
# 환경 변수는 수집 배치 작업 정의에서 그대로 가져온다: DB_HOST, DB_PORT, DB_NAME, DB_CREDENTIALS(RDS 관리 비밀 값 JSON)
# 마지막 줄에 DB_OK 또는 DB_FAIL을 찍는다.
set -u
user=$(printf '%s' "${DB_CREDENTIALS:-}" | sed -n 's/.*"username"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
pass=$(printf '%s' "${DB_CREDENTIALS:-}" | sed -n 's/.*"password"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
if [ -z "$user" ] || [ -z "$pass" ]; then
  echo "DB_CREDENTIALS를 읽지 못했다(실행 역할의 비밀 값 권한)"
  echo DB_FAIL
  exit 1
fi
if PGPASSWORD="$pass" psql "host=${DB_HOST} port=${DB_PORT} dbname=${DB_NAME} user=${user} sslmode=require connect_timeout=10" \
     -tAc "select 'server ' || current_setting('server_version')"; then
  echo DB_OK
else
  echo DB_FAIL
  exit 1
fi
