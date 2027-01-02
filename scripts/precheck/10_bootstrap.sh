#!/usr/bin/env bash
# 10. state 버킷 만들기(bootstrap/)와 backend.<환경>.hcl 만들기
#
# - state 잠금은 S3 잠금 파일(use_lockfile)이라 DynamoDB 잠금 테이블은 만들지 않는다.
# - bootstrap state는 로컬 파일이다. 계정이 섞이지 않게 환경마다 작업 공간(workspace)을 나눈다
#   (bootstrap/terraform.tfstate.d/<환경>/, 커밋하지 않음).
# - 사전 점검은 권한 목록(80_permissions.sh)용 CloudTrail 추적(S3)과 Access Analyzer 정책 생성 역할을
#   **맨 먼저** 만든다(create_precheck_trail=true). 그 뒤의 state 버킷·본체 apply 작업이 모두 기록된다.
#   99_leftovers.sh가 지운다. 추적을 만든 시각이 apply-times.md 첫 줄(80의 시작 시각)이 된다.
# - 사전 점검 state 버킷은 venfit-central-precheck-tfstate-<계정 ID>다. 운영 버킷(venfit-central-tfstate-*)은 건드리지 않는다.
# - 사전 점검은 GitHub 역할을 만들지 않는다(create_github_roles=false). 운영 계정은 기본값(true).
#
# 사용: AWS_PROFILE=<프로필> scripts/precheck/10_bootstrap.sh [--env precheck|prod] [--dry-run] [--yes]
# shellcheck source=scripts/precheck/lib.sh
source "$(dirname "$0")/lib.sh"
parse_args "$@"
confirm_account
require_no_prod_stack

BOOT="${REPO_ROOT}/bootstrap"
extra=()
if [ "$ENV_NAME" = "precheck" ]; then extra+=("${PRECHECK_BOOT_VARS[@]}" -var create_precheck_trail=true); fi

log "bootstrap init (작업 공간 ${ENV_NAME})"
run terraform -chdir="$BOOT" init -input=false
run terraform -chdir="$BOOT" workspace select -or-create "$ENV_NAME"

# 예전 사전 점검은 운영과 같은 이름의 버킷을 썼다. 로컬 state에 그 버킷이 남아 있으면 목록에서만 뺀다(AWS의 버킷은 그대로).
if [ "$ENV_NAME" = "precheck" ] && [ "$DRY_RUN" -eq 0 ]; then
  old=$(boot_out state_bucket)
  if [ -n "$old" ] && [ "$old" != "$(precheck_state_bucket)" ]; then
    mapfile -t addrs < <(terraform -chdir="$BOOT" state list | tr -d '\r' | grep -E '^aws_s3_bucket[a-z_]*\.tfstate$')
    if [ "${#addrs[@]}" -gt 0 ]; then
      confirm "사전 점검의 로컬 bootstrap state에서 옛 버킷 ${old}을 뺀다(AWS의 버킷은 지우지 않는다)."
      terraform -chdir="$BOOT" state rm "${addrs[@]}"
    fi
  fi
fi

start=$(date +%s)
if [ "$ENV_NAME" = "precheck" ]; then
  log "1) 사전 점검 추적·Access Analyzer 역할 먼저(이후 작업이 모두 기록되게)"
  run terraform -chdir="$BOOT" plan -input=false -var "aws_profile=${AWS_PROFILE:-}" "${extra[@]}" \
    -target=aws_cloudtrail.precheck -target=aws_iam_role_policy.access_analyzer -out=trail.tfplan
  confirm "위 plan으로 사전 점검 추적(S3)과 Access Analyzer 역할을 만든다."
  run terraform -chdir="$BOOT" apply -input=false trail.tfplan
  run rm -f "${BOOT}/trail.tfplan"
  if [ "$DRY_RUN" -eq 0 ]; then
    T="${RESULTS_DIR}/apply-times.md"
    [ -f "$T" ] || printf '| 단계 | 시각 | 걸린 시간(초) |\n|---|---|---|\n' > "$T"
    echo "| 사전 점검 추적 시작 | $(date '+%Y-%m-%d %H:%M:%S') | $(( $(date +%s) - start )) |" >> "$T"
  fi
  log "2) 나머지 bootstrap(state 버킷)"
fi
run terraform -chdir="$BOOT" plan -input=false -var "aws_profile=${AWS_PROFILE:-}" "${extra[@]}" -out=bootstrap.tfplan
confirm "위 plan으로 state 버킷을 만든다."
run terraform -chdir="$BOOT" apply -input=false bootstrap.tfplan
run rm -f "${BOOT}/bootstrap.tfplan"
log "bootstrap 걸린 시간: $(( $(date +%s) - start ))초"

if [ "$DRY_RUN" -eq 1 ]; then
  bucket="DRY_RUN_STATE_BUCKET"
else
  bucket=$(terraform -chdir="$BOOT" output -raw state_bucket)
fi

key="central/terraform.tfstate"
if [ "$ENV_NAME" = "precheck" ]; then
  key="precheck/terraform.tfstate"
  if [ "$DRY_RUN" -eq 0 ] && [ "$bucket" != "$(precheck_state_bucket)" ]; then
    echo "state 버킷이 사전 점검용이 아니다: ${bucket}" >&2; exit 1
  fi
fi

out="${REPO_ROOT}/${BACKEND_FILE}"
log "${BACKEND_FILE} 만들기 (커밋하지 않음)"
if [ "$DRY_RUN" -eq 1 ]; then
  echo "[dry-run] write ${out}: bucket=${bucket}, key=${key}, profile=${AWS_PROFILE:-}"
else
  cat > "$out" <<EOF
# scripts/precheck/10_bootstrap.sh가 만든 파일. 커밋하지 않는다.
bucket       = "${bucket}"
key          = "${key}"
region       = "${AWS_REGION}"
use_lockfile = true
profile      = "${AWS_PROFILE}"
EOF
  echo "${out}:"; cat "$out"
fi
log "다음: scripts/precheck/20_apply.sh --env ${ENV_NAME}"
