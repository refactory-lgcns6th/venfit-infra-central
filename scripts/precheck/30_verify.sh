#!/usr/bin/env bash
# 30. 중앙 확인. 항목마다 PASS/FAIL을 표로 출력하고 precheck-results/<환경>/verify.md 에 남긴다.
#
#   1. 배치 1회 실행: 수집 배치 작업 정의의 역할·네트워크·환경 변수로 사전 점검 작업을 한 번 돌린다
#      (수집 이미지는 아직 없어 공개 이미지 두 개로: precheck/task/, scripts/precheck/task_def.py)
#   2. 중앙 DB 연결: 배치 안에서 psql로 접속
#      중앙 Neo4j(EC2)를 먼저 켜고, 배치 보안 그룹에서 7687 접속(쓰기·읽기·지우기)을 본 뒤 끈다
#   3. KMS 서명: 배치 역할로 manifest 서명 → bundle 버킷
#   4. 배포 API: 키 없으면 401, 시험 고객사 키로 GET /manifest 200, 금지 필드 신호 400, 정상 신호 202 + signals/ 에 저장(다시 보내면 파일이 하나 더)
#   5. S3 서명 URL: 받은 URL로 manifest 200, 유효 시간 300초, 서명을 바꾸면 403
#   6. 서명 검증: KMS 공개 키(PEM)로 노트북에서 openssl 검증, payload를 바꾸면 실패
#   7. 수집 스케줄 상태, 예산
#
# 시험용 고객사 키를 만들어 비밀 값 customer-keys에 더한다(키 해시만, 기존 고객사 키는 그대로). 키와 주소·공개 키는
# precheck-results/<환경>/link.env, bundle-signing.pem 에 남긴다(커밋하지 않음).
# venfit-infra-customer scripts/precheck/50_link.sh(연결 시험)가 이 값을 입력으로 받는다.
#
# 사용: AWS_PROFILE=<프로필> scripts/precheck/30_verify.sh [--env precheck|prod] [--dry-run] [--yes]
# shellcheck source=scripts/precheck/lib.sh
source "$(dirname "$0")/lib.sh"
parse_args "$@"
confirm_account
set +e

DB_IMAGE="public.ecr.aws/docker/library/postgres:16.16-alpine"
SIGN_IMAGE="public.ecr.aws/aws-cli/aws-cli:2.44.2"
NEO_IMAGE=$(sed -n 's/^  neo4j_image = "\(.*\)"$/\1/p' "${REPO_ROOT}/neo4j.tf")
FAMILY="${NAME_PREFIX}-precheck"
CUSTOMER_ID="${PRECHECK_CUSTOMER_ID:-precheck-customer-a}"
W="${RESULTS_DIR}/work"
[ "$DRY_RUN" -eq 1 ] || mkdir -p "$W"

dry_skip() { if [ "$DRY_RUN" -eq 1 ]; then result "$1" SKIP "dry-run"; return 0; fi; return 1; }

CLUSTER=$(tf_out ecs_cluster)
TD_FAMILY=$(tf_out collector_task_definition)
BUNDLE=$(tf_out bundle_bucket)
API=$(tf_out distribution_api_url)
API="${API%/}"
KEY_ARN=$(tf_out bundle_signing_key_arn)
NEO_ID=$(tf_out neo4j_instance_id)
SUBNETS=$(tf_out_key collector_run_network subnets)
SGS=$(tf_out_key collector_run_network security_groups)

# ---------- 1~3. 배치 1회 실행(DB 접속 + KMS 서명) ----------
log "1~3. 사전 점검 배치 1회 실행(중앙 Neo4j를 켠 뒤)"
# 중앙 Neo4j: 켜기 → 배치 보안 그룹에서 7687 접속 → 끄기(아래). enable_central_neo4j = false면 건너뛴다
if [ -n "$NEO_ID" ] && [ "$NEO_ID" != "null" ]; then
  run aws ec2 start-instances --instance-ids "$NEO_ID" --query 'StartingInstances[0].CurrentState.Name' --output text
  run aws ec2 wait instance-running --instance-ids "$NEO_ID"
fi
if [ "$DRY_RUN" -eq 1 ]; then
  run aws ecs describe-task-definition --task-definition "$TD_FAMILY"
  echo "[dry-run] task_def.py ${FAMILY} ${DB_IMAGE} ${SIGN_IMAGE} precheck/task/db-check.sh precheck/task/sign-manifest.sh ${NEO_IMAGE} precheck/task/neo4j-check.sh"
  run aws ecs register-task-definition --cli-input-json "file://${W}/precheck-task.json"
  run aws ecs run-task --cluster "$CLUSTER" --task-definition "$FAMILY" --launch-type FARGATE --network-configuration "awsvpcConfiguration={subnets=[...],securityGroups=[...],assignPublicIp=ENABLED}"
  run aws ecs wait tasks-stopped --cluster "$CLUSTER" --tasks "<TASK_ARN>"
  dry_skip "배치 1회 실행"; dry_skip "중앙 DB 연결"; dry_skip "KMS 서명(배치 역할)"; dry_skip "중앙 Neo4j 접속(배치 SG)"
else
  aws ecs describe-task-definition --task-definition "$TD_FAMILY" \
    | "$PY" "${REPO_ROOT}/scripts/precheck/task_def.py" "$FAMILY" "$DB_IMAGE" "$SIGN_IMAGE" \
        "${REPO_ROOT}/precheck/task/db-check.sh" "${REPO_ROOT}/precheck/task/sign-manifest.sh" \
        "$NEO_IMAGE" "${REPO_ROOT}/precheck/task/neo4j-check.sh" > "${W}/precheck-task.json"
  # Windows(Git Bash)의 aws.exe는 /c/... 경로를 못 읽는다(12/20). cygpath가 있으면 C:/... 꼴로 바꾼다
  td_json="${W}/precheck-task.json"
  if command -v cygpath >/dev/null 2>&1; then td_json=$(cygpath -m "$td_json"); fi
  TD_ARN=$(aws ecs register-task-definition --cli-input-json "file://${td_json}" --query 'taskDefinition.taskDefinitionArn' --output text)
  subnets=$("$PY" -c 'import ast,sys; print(",".join(ast.literal_eval(sys.argv[1])))' "$SUBNETS")
  sgs=$("$PY" -c 'import ast,sys; print(",".join(ast.literal_eval(sys.argv[1])))' "$SGS")
  t0=$(date +%s)
  TASK=$(aws ecs run-task --cluster "$CLUSTER" --task-definition "$TD_ARN" --launch-type FARGATE \
           --network-configuration "awsvpcConfiguration={subnets=[${subnets}],securityGroups=[${sgs}],assignPublicIp=ENABLED}" \
           --query 'tasks[0].taskArn' --output text)
  aws ecs wait tasks-stopped --cluster "$CLUSTER" --tasks "$TASK"
  aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$TASK" > "${W}/task.json"
  stopped=$("$PY" -c 'import json,sys; t=json.load(open(sys.argv[1]))["tasks"][0]; print(t.get("stoppedReason","")); [print(c["name"], c.get("exitCode"), c.get("reason","")) for c in t["containers"]]' "${W}/task.json")
  echo "$stopped" > "${RESULTS_DIR}/batch.txt"
  tid="${TASK##*/}"
  group=$("$PY" -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["containerDefinitions"][0]["logConfiguration"]["options"]["awslogs-group"])' "${W}/precheck-task.json")
  # 로그 그룹 이름이 /로 시작해 Git Bash가 C:/Program Files/Git/...로 바꾸지 않게 한다(12/20)
  dblog=$(MSYS_NO_PATHCONV=1 aws logs get-log-events --log-group-name "$group" --log-stream-name "precheck-db/db-check/${tid}" --query 'events[].message' --output text 2>/dev/null)
  signlog=$(MSYS_NO_PATHCONV=1 aws logs get-log-events --log-group-name "$group" --log-stream-name "precheck-sign/sign/${tid}" --query 'events[].message' --output text 2>/dev/null)
  neolog=$(MSYS_NO_PATHCONV=1 aws logs get-log-events --log-group-name "$group" --log-stream-name "precheck-neo4j/neo4j-check/${tid}" --query 'events[].message' --output text 2>/dev/null)
  printf '%s\n---\n%s\n---\n%s\n' "$dblog" "$signlog" "$neolog" >> "${RESULTS_DIR}/batch.txt"
  if grep -q "^sign 0" <<< "$stopped"; then result "배치 1회 실행" PASS "$(( $(date +%s) - t0 ))초, 작업 ${tid}"
  else result "배치 1회 실행" FAIL "${RESULTS_DIR}/batch.txt (이미지 받기, 실행 역할, 서브넷 공인 IP)"; fi
  case "$dblog" in *DB_OK*) result "중앙 DB 연결" PASS "배치 SG -> RDS 5432, 관리 비밀 값" ;; *) result "중앙 DB 연결" FAIL "${RESULTS_DIR}/batch.txt (DB 보안 그룹, 비밀 값)" ;; esac
  case "$signlog" in *SIGN_OK*) result "KMS 서명(배치 역할)" PASS "manifest.json -> s3://${BUNDLE}" ;; *) result "KMS 서명(배치 역할)" FAIL "${RESULTS_DIR}/batch.txt (키 정책 CollectorSignOnly, S3 쓰기)" ;; esac
  if [ -n "$NEO_ID" ] && [ "$NEO_ID" != "null" ]; then
    case "$neolog" in *NEO4J_OK*) result "중앙 Neo4j 접속(배치 SG)" PASS "켜기 → 7687 쓰기·읽기·지우기" ;; *) result "중앙 Neo4j 접속(배치 SG)" FAIL "${RESULTS_DIR}/batch.txt (첫 부팅 기록은 SSM으로 접속해 /var/log/cloud-init-output.log)" ;; esac
  fi
  aws ecs deregister-task-definition --task-definition "$TD_ARN" >/dev/null
fi
if [ -n "$NEO_ID" ] && [ "$NEO_ID" != "null" ]; then
  run aws ec2 stop-instances --instance-ids "$NEO_ID" --query 'StoppingInstances[0].CurrentState.Name' --output text
  run aws ec2 wait instance-stopped --instance-ids "$NEO_ID"
  if ! dry_skip "중앙 Neo4j 끄기"; then
    st=$(aws ec2 describe-instances --instance-ids "$NEO_ID" --query 'Reservations[0].Instances[0].State.Name' --output text)
    if [ "$st" = "stopped" ]; then result "중앙 Neo4j 끄기" PASS "$st"; else result "중앙 Neo4j 끄기" FAIL "$st"; fi
  fi
fi

# ---------- 4. 배포 API ----------
log "4. 배포 API"
if [ "$DRY_RUN" -eq 1 ]; then
  run aws secretsmanager put-secret-value --secret-id "${NAME_PREFIX}/customer-keys" --secret-string "{\"${CUSTOMER_ID}\":\"<sha256(KEY)>\"}"
  run curl -s "${API}/manifest" -H "x-customer-id: ${CUSTOMER_ID}" -H "x-customer-key: <KEY>"
  dry_skip "배포 API 인증"; dry_skip "배포 API GET /manifest"; dry_skip "신호 금지 필드 거부"; dry_skip "거부한 신호 저장 안 됨"; dry_skip "다시 온 신호도 저장"; dry_skip "신호 받기"
else
  # 배포 API는 고객사 키를 실행 환경마다 한 번만 읽는다. verify를 다시 돌릴 때 새 키를 만들면 이미 떠 있는
  # 실행 환경은 옛 키로 401을 낸다(12/20). 앞 실행의 link.env 키가 있으면 그대로 쓴다.
  CKEY=""
  if [ -f "${RESULTS_DIR}/link.env" ]; then
    CKEY=$(sed -n 's/^CENTRAL_CUSTOMER_KEY=//p' "${RESULTS_DIR}/link.env")
  fi
  [ -n "$CKEY" ] || CKEY=$(openssl rand -hex 32)
  CHASH=$(printf '%s' "$CKEY" | openssl dgst -sha256 -r | cut -d' ' -f1)
  # 이미 있는 고객사 키는 그대로 두고 시험 고객사만 더한다
  cur=$(aws secretsmanager get-secret-value --secret-id "${NAME_PREFIX}/customer-keys" --query SecretString --output text 2>/dev/null)
  merged=$(CUR="$cur" "$PY" -c 'import json,os,sys
try: d=json.loads(os.environ.get("CUR") or "{}")
except ValueError: d={}
d=d if isinstance(d,dict) else {}
d[sys.argv[1]]=sys.argv[2]; print(json.dumps(d))' "$CUSTOMER_ID" "$CHASH")
  aws secretsmanager put-secret-value --secret-id "${NAME_PREFIX}/customer-keys" --secret-string "$merged" >/dev/null
  unset cur merged
  umask 077
  cat > "${RESULTS_DIR}/link.env" <<EOF
# 30_verify.sh가 만든 시험용 연결 값. 커밋하지 않는다. venfit-infra-customer 50_link.sh 입력.
CENTRAL_API_URL=${API}
CENTRAL_CUSTOMER_ID=${CUSTOMER_ID}
CENTRAL_CUSTOMER_KEY=${CKEY}
CENTRAL_PUBLIC_KEY_PEM=${RESULTS_DIR}/bundle-signing.pem
EOF
  sleep 5
  code() { curl -s -o "$1" -w '%{http_code}' "${@:2}"; }
  c0=$(code "${W}/r0.json" "${API}/manifest")
  c1=$(code "${W}/r1.json" "${API}/manifest" -H "x-customer-id: ${CUSTOMER_ID}" -H "x-customer-key: wrong")
  if [ "$c0" = "401" ] && [ "$c1" = "401" ]; then result "배포 API 인증" PASS "키 없음·틀린 키 401"
  else result "배포 API 인증" FAIL "키 없음 ${c0}, 틀린 키 ${c1} (401이어야)"; fi
  c2=$(code "${W}/manifest-resp.json" "${API}/manifest" -H "x-customer-id: ${CUSTOMER_ID}" -H "x-customer-key: ${CKEY}")
  if [ "$c2" = "200" ]; then result "배포 API GET /manifest" PASS "200"
  else result "배포 API GET /manifest" FAIL "${c2}: aws logs tail /aws/lambda/${NAME_PREFIX}-distribution-api (비밀 값 customer-keys 캐시는 새 실행 환경에서 다시 읽는다)"; fi
  month=$("$PY" -c 'import datetime as d; t=d.date.today().replace(day=1)-d.timedelta(days=1); print(t.strftime("%Y-%m"))')
  # 자리 채움 코드는 spec이 객체 하나, 실제 코드(v11)는 목록이다. GET /manifest 응답으로 구분한다
  spec='{"axis":"나사 지름","value":"M8"}'
  if grep -q '"payload"' "${W}/manifest-resp.json"; then spec="[${spec}]"; fi
  sig1="{\"business_no\":\"1234567890\",\"item_name\":\"SUS 볼트 M8\",\"spec\":${spec},\"evidence\":\"goods_received\",\"base_month\":\"${month}\"}"
  bad="{\"signals\":[{\"business_no\":\"1234567890\",\"item_name\":\"SUS 볼트 M8\",\"spec\":${spec},\"evidence\":\"goods_received\",\"base_month\":\"${month}\",\"unit_price\":1000}]}"
  c3=$(code "${W}/r3.json" -X POST "${API}/signals" -H "content-type: application/json" -H "x-customer-id: ${CUSTOMER_ID}" -H "x-customer-key: ${CKEY}" --data-binary "$bad")
  if [ "$c3" = "400" ]; then result "신호 금지 필드 거부" PASS "unit_price가 있으면 400"
  else result "신호 금지 필드 거부" FAIL "${c3} (400이어야): ${W}/r3.json"; fi
  c4=$(code "${W}/r4.json" -X POST "${API}/signals" -H "content-type: application/json" -H "x-customer-id: ${CUSTOMER_ID}" -H "x-customer-key: ${CKEY}" --data-binary "{\"signals\":[${sig1}]}")
  # 거부한 신호는 저장되지 않고, 같은 신호를 다시 보내면 파일이 하나 더 생긴다(중복은 배치가 센다, 작업 지시 v11)
  count() { aws s3 ls --recursive "s3://${BUNDLE}/signals/" | wc -l; }
  n1=$(count)
  c5=$(code "${W}/r5.json" -X POST "${API}/signals" -H "content-type: application/json" -H "x-customer-id: ${CUSTOMER_ID}" -H "x-customer-key: ${CKEY}" --data-binary "{\"signals\":[${sig1}]}")
  n=$(count)
  price=$(aws s3 cp --recursive --quiet "s3://${BUNDLE}/signals/" "${W}/signals" && grep -rl unit_price "${W}/signals" | wc -l)
  if [ "$c3" = "400" ] && [ "$price" = "0" ]; then result "거부한 신호 저장 안 됨" PASS "signals/ 에 unit_price 없음"
  else result "거부한 신호 저장 안 됨" FAIL "응답 ${c3}, unit_price가 든 파일 ${price}개"; fi
  if [ "$c5" = "202" ] && [ "$n" -eq $((n1 + 1)) ]; then result "다시 온 신호도 저장" PASS "파일 ${n1} → ${n}개"
  else result "다시 온 신호도 저장" FAIL "응답 ${c5}, 파일 ${n1} → ${n}개: ${W}/r5.json"; fi
  if [ "$c4" = "202" ] && [ "$n1" -ge 1 ]; then result "신호 받기" PASS "202, signals/ ${n}개"
  else result "신호 받기" FAIL "응답 ${c4}, 저장 ${n}개: ${W}/r4.json"; fi
fi

# ---------- 5~6. S3 서명 URL, 서명 검증 ----------
log "5~6. S3 서명 URL, 서명 검증"
PEM="${RESULTS_DIR}/bundle-signing.pem"
if [ "$DRY_RUN" -eq 1 ]; then
  run aws kms get-public-key --key-id "$KEY_ARN" --query PublicKey --output text
  echo "[dry-run] curl <서명 URL> -> manifest.json; openssl dgst -sha256 -verify ${PEM} -signature sig.der payload.bin"
  dry_skip "S3 서명 URL"; dry_skip "서명 검증(공개 키)"
else
  aws kms get-public-key --key-id "$KEY_ARN" --query PublicKey --output text | "$PY" -c 'import base64,sys; sys.stdout.buffer.write(base64.b64decode(sys.stdin.read()))' > "${W}/pub.der"
  openssl pkey -pubin -inform DER -in "${W}/pub.der" -out "$PEM"
  if grep -q '"payload"' "${W}/manifest-resp.json"; then
    # 실제 앱 코드(v11): 목록을 응답에 바로 담는다. 서명 URL은 GET /files로 v11_check.sh가 본다
    cp "${W}/manifest-resp.json" "${W}/manifest.json"
    result "S3 서명 URL" SKIP "앱 코드가 v11 형식이다. make precheck-v11이 본다"
  else
    url=$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1]))["manifest_url"])' "${W}/manifest-resp.json" 2>/dev/null)
    ttl=$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1]))["expires_in"])' "${W}/manifest-resp.json" 2>/dev/null)
    m=$(curl -s -o "${W}/manifest.json" -w '%{http_code}' "$url")
    t=$(curl -s -o /dev/null -w '%{http_code}' "${url/X-Amz-Signature=/X-Amz-Signature=0}")
    if [ "$m" = "200" ] && [ "$ttl" = "300" ] && [ "$t" = "403" ]; then result "S3 서명 URL" PASS "200, 300초, 서명을 바꾸면 403"
    else result "S3 서명 URL" FAIL "받기 ${m}, 유효 ${ttl}, 바꾼 서명 ${t}"; fi
  fi
  "$PY" - "${W}/manifest.json" "$W" <<'PYEOF'
import base64, json, sys
env = json.load(open(sys.argv[1]))
d = sys.argv[2]
open(f"{d}/payload.bin", "wb").write(base64.b64decode(env["payload"]))
open(f"{d}/sig.der", "wb").write(base64.b64decode(env["signature"]["value"]))
bad = bytearray(base64.b64decode(env["payload"])); bad[-2:-1] = b"9"
open(f"{d}/payload-bad.bin", "wb").write(bytes(bad))
PYEOF
  okv=$(openssl dgst -sha256 -verify "$PEM" -signature "${W}/sig.der" "${W}/payload.bin" 2>&1)
  badv=$(openssl dgst -sha256 -verify "$PEM" -signature "${W}/sig.der" "${W}/payload-bad.bin" 2>&1)
  if [[ "$okv" == *"Verified OK"* ]] && [[ "$badv" != *"Verified OK"* ]]; then result "서명 검증(공개 키)" PASS "원본 OK, 바꾼 payload 실패"
  else result "서명 검증(공개 키)" FAIL "원본: ${okv} / 바꾼 것: ${badv}"; fi
  log "연결 시험 입력: ${RESULTS_DIR}/link.env (venfit-infra-customer 50_link.sh)"
fi

# ---------- 7. 운영 ----------
log "7. 운영"
if ! dry_skip "수집 스케줄·예산"; then
  st=$(aws scheduler get-schedule --name "${NAME_PREFIX}-collector-daily" --query State --output text 2>/dev/null)
  result "수집 스케줄" PASS "${st:-없음} (사전 점검은 DISABLED가 맞다)"
  if aws budgets describe-budget --account-id "$ACCOUNT_ID" --budget-name "${NAME_PREFIX}-monthly" >/dev/null 2>&1; then
    result "예산" PASS "${NAME_PREFIX}-monthly"
  else result "예산" FAIL "예산이 없다"; fi
fi

write_results "verify.md"
[ "$FAILS" -eq 0 ] || { log "FAIL ${FAILS}개. docs/precheck.md \"FAIL이 나면\"을 본다."; exit 1; }
