#!/usr/bin/env bash
# 90. 지우기. 사전 점검 작업 정의를 정리하고 terraform destroy.
#
# envs/<환경>.tfvars에 지우기 값이 들어 있어야 한다(사전 점검 예시는 이미 들어 있다):
#   db_deletion_protection = false, force_destroy_data = true, db_skip_final_snapshot = true, secret_recovery_window_days = 0
# 서명 KMS 키는 7일(최소) 삭제 대기로 남는다(별칭은 바로 지워진다).
# 사전 점검은 destroy 뒤 삭제 대기 비밀 값을 바로 지운다(이 계정을 1/12 전에 운영 계정으로 다시 쓴다).
#
# 사용: AWS_PROFILE=<프로필> scripts/precheck/90_destroy.sh [--env precheck|prod] [--dry-run] [--yes]
# shellcheck source=scripts/precheck/lib.sh
source "$(dirname "$0")/lib.sh"
parse_args "$@"
confirm_account

cd "$REPO_ROOT"
if [ "$DRY_RUN" -eq 0 ]; then
  for k in 'db_deletion_protection *= *false' 'force_destroy_data *= *true'; do
    grep -Eq "^[[:space:]]*${k}" "$VAR_FILE" || { echo "${VAR_FILE}에 '${k}'가 없다. 지우기 값부터 넣는다." >&2; exit 1; }
  done
fi
require_wipe_values
require_precheck_backend
confirm "환경 ${ENV_NAME}의 중앙 자원을 모두 지운다. 되돌릴 수 없다."

log "1) 사전 점검 작업 정의(${NAME_PREFIX}-precheck) 정리"
arns=$(query aws ecs list-task-definitions --family-prefix "${NAME_PREFIX}-precheck" --query 'taskDefinitionArns[]' --output text)
for a in $arns; do
  [ "$a" = "DRY_RUN" ] && continue
  [ "$a" = "None" ] && continue
  run aws ecs deregister-task-definition --task-definition "$a" --query 'taskDefinition.status' --output text
done

log "2) terraform destroy"
t0=$(date +%s)
run terraform init -input=false -reconfigure -backend-config="$BACKEND_FILE"
# 위 confirm에서 이미 물었다. -auto-approve가 없으면 -input=false 때문에 "error asking for approval: EOF"로 멈춘다(고객사 12/19·12/20)
run terraform destroy -input=false -auto-approve -var-file="$VAR_FILE"
log "destroy 걸린 시간: $(( $(date +%s) - t0 ))초"
if [ "$DRY_RUN" -eq 0 ]; then echo "| destroy 끝 | $(date '+%Y-%m-%d %H:%M:%S') | $(( $(date +%s) - t0 )) |" >> "${RESULTS_DIR}/apply-times.md"; fi
log "3) 삭제 대기 비밀 값 바로 지우기(사전 점검만)"
purge_planned_secrets
log "다음: scripts/precheck/99_leftovers.sh --env ${ENV_NAME}"
