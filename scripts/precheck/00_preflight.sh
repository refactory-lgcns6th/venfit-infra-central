#!/usr/bin/env bash
# 00. 계정 사전 확인(조회만, 아무것도 만들지 않는다)
#   자격 증명(루트 아님), 리전, 노트북 도구, VPC 한도(같은 계정에서 venfit-infra-customer를 지운 뒤 시작한다. 남은 VPC가 있으면 함께 센다), Fargate vCPU 한도, Lambda 동시 실행 한도
#
# 사용: AWS_PROFILE=<프로필> scripts/precheck/00_preflight.sh [--env precheck|prod] [--dry-run] [--yes]
# shellcheck source=scripts/precheck/lib.sh
source "$(dirname "$0")/lib.sh"
parse_args "$@"
set +e

if [ "$DRY_RUN" -eq 1 ]; then
  log "dry-run: 아래를 조회한다"
  cat <<'LIST'
  - aws sts get-caller-identity (루트 아님, 계정 확인)
  - 노트북 도구: terraform 1.10 이상, aws v2, python3, openssl, curl
  - aws ec2 describe-vpcs + service-quotas (VPC 한도: 지금 있는 VPC + 중앙 1개)
  - aws service-quotas list-service-quotas (Fargate On-Demand vCPU), aws lambda get-account-settings (동시 실행)
LIST
  exit 0
fi

ok()  { result "$1" PASS "$2"; }
quota() { # $1 service-code, $2 JMESPath 조건(이름으로 찾는다. 계정 값이 없으면 기본값)
  local v
  # 목록이 여러 쪽으로 나뉘면 --output text는 빈 쪽마다 None을 찍는다. 첫 값만 쓴다
  v=$(aws service-quotas list-service-quotas --service-code "$1" \
        --query "Quotas[?$2].Value | [0]" --output text 2>/dev/null | grep -v '^None$' | head -n 1 || true)
  if [ -z "$v" ] || [ "$v" = "None" ]; then
    v=$(aws service-quotas list-aws-default-service-quotas --service-code "$1" \
          --query "Quotas[?$2].Value | [0]" --output text 2>/dev/null | grep -v '^None$' | head -n 1 || true)
  fi
  [ "$v" = "None" ] && v=""
  printf '%s' "${v%%.*}"
}
bad() { result "$1" FAIL "$2"; }

for c in terraform aws openssl curl; do
  if command -v "$c" >/dev/null 2>&1; then ok "도구 ${c}" "$(command -v "$c")"; else bad "도구 ${c}" "설치한다"; fi
done
if "$PY" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' 2>/dev/null; then ok "도구 python" "$PY"; else bad "도구 python" "python3 3.8 이상을 설치한다"; fi
tfv=$(terraform version -json 2>/dev/null | "$PY" -c 'import json,sys; print(json.load(sys.stdin)["terraform_version"])' 2>/dev/null)
if "$PY" -c 'import sys; v=[int(x) for x in sys.argv[1].split(".")[:2]]; sys.exit(0 if v >= [1, 10] else 1)' "${tfv:-0.0}" 2>/dev/null; then
  ok "terraform 버전" "$tfv"; else bad "terraform 버전" "${tfv:-없음}, 1.10 이상(S3 잠금 파일)"; fi
case "$(aws --version 2>&1)" in aws-cli/2.*) ok "aws 버전" "v2" ;; *) bad "aws 버전" "AWS CLI v2를 설치한다" ;; esac
if [ "$AWS_REGION" = "ap-northeast-2" ]; then ok "리전" "$AWS_REGION"; else bad "리전" "${AWS_REGION}이다. ap-northeast-2로 둔다."; fi

confirm_account

vpcs=$(aws ec2 describe-vpcs --query 'length(Vpcs)' --output text)
vpc_quota=$(quota vpc "QuotaName=='VPCs per Region'")
need=$(( vpcs + 1 ))
if [ -n "$vpc_quota" ] && [ "$vpc_quota" -ge "$need" ]; then ok "VPC 한도" "지금 ${vpcs}개 + 중앙 1개 <= 한도 ${vpc_quota}"
else bad "VPC 한도" "지금 ${vpcs}개, 한도 ${vpc_quota:-?}. 남은 VPC를 지우거나 한도를 늘린다"; fi

fg=$(quota fargate "contains(QuotaName, 'On-Demand vCPU')")
if [ -n "$fg" ] && [ "$fg" -ge 1 ]; then ok "Fargate vCPU 한도" "$fg"; else bad "Fargate vCPU 한도" "${fg:-조회 실패}"; fi

lam=$(aws lambda get-account-settings --query 'AccountLimit.ConcurrentExecutions' --output text 2>/dev/null)
if [ -n "$lam" ] && [ "$lam" -ge 10 ]; then ok "Lambda 동시 실행 한도" "$lam"; else bad "Lambda 동시 실행 한도" "${lam:-조회 실패}"; fi

write_results "preflight.md"
[ "$FAILS" -eq 0 ] || { log "FAIL ${FAILS}개. 고친 뒤 다시 돌린다."; exit 1; }
log "다음: scripts/precheck/10_bootstrap.sh --env ${ENV_NAME}"
