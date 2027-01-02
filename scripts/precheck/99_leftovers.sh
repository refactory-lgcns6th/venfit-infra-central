#!/usr/bin/env bash
# 99. 사전 점검 추적·Access Analyzer 역할 지우기(bootstrap) + 남은 자원 찾기(조회만). 남은 게 있으면 목록과 지우는 명령을 출력한다. 지우는 것은 사람이 한다.
# 대상(이름이 venfit-central로 시작하는 것): RDS 인스턴스·스냅샷, S3 버킷(그 환경의 state 버킷 포함), ECR, 비밀 값, 로그 그룹,
#   ECS 클러스터, 사전 점검 작업 정의, Lambda, 스케줄, 중앙 Neo4j(EC2·디스크·스냅샷·DLM), VPC, IAM 역할, KMS 키(삭제 대기가 아닌 것)
# 사전 점검에서는 운영용 state 버킷(venfit-central-tfstate-*)과 GitHub 역할(venfit-central-github-*)을 남은 자원으로 세지 않는다.
#
# 사용: AWS_PROFILE=<프로필> scripts/precheck/99_leftovers.sh [--env precheck|prod] [--dry-run] [--yes]
# shellcheck source=scripts/precheck/lib.sh
source "$(dirname "$0")/lib.sh"
parse_args "$@"
confirm_account
require_no_prod_stack
set +e

P="$NAME_PREFIX"

# 사전 점검 추적·역할은 bootstrap에서 create_precheck_trail=false로 다시 apply해 지운다(state 버킷은 그대로).
# 80_permissions.sh(권한 목록)를 돌린 뒤에 지운다. 추적 버킷은 force_destroy라 로그와 함께 지워진다.
if [ "$ENV_NAME" = "precheck" ]; then
  BOOT="${REPO_ROOT}/bootstrap"
  if [ -n "$(boot_out precheck_trail_arn)" ]; then
    log "사전 점검 추적·Access Analyzer 역할 지우기"
    confirm "80_permissions.sh로 권한 목록을 뽑았는가? 추적과 로그를 지운다."
    run terraform -chdir="$BOOT" workspace select "$ENV_NAME"
    # 바로 위 confirm에서 이미 물었다. -auto-approve가 없으면 "error asking for approval: EOF"로 멈춘다
    run terraform -chdir="$BOOT" apply -input=false -auto-approve -var "aws_profile=${AWS_PROFILE:-}" \
      "${PRECHECK_BOOT_VARS[@]}" -var create_precheck_trail=false
  else
    log "사전 점검 추적이 이미 없다"
  fi
fi

# 운영 bootstrap이 만든 것은 사전 점검의 남은 자원이 아니다
not_bucket=""; not_role=""; state_label="tfstate"
if [ "$ENV_NAME" = "precheck" ]; then
  not_bucket=" && !starts_with(Name, '${P}-tfstate-')"
  not_role=" && !starts_with(RoleName, '${P}-github-')"
  state_label="precheck-tfstate"
fi

found=0
show() { # $1 종류, $2 목록, $3 지우는 명령 틀(%s 자리에 ID)
  local kind="$1" list="$2" cmd="$3" id
  if [ "$DRY_RUN" -eq 1 ]; then return; fi
  if [ -z "$list" ] || [ "$list" = "None" ]; then result "$kind" PASS "남은 것 없음"; return; fi
  result "$kind" FAIL "$(tr '\n\t' '  ' <<< "$list")"
  found=1
  for id in $list; do printf '  지우기: %s\n' "${cmd//%s/$id}"; done
}

show "RDS 인스턴스" "$(query aws rds describe-db-instances --query "DBInstances[?starts_with(DBInstanceIdentifier, '${P}')].DBInstanceIdentifier" --output text)" \
  "aws rds delete-db-instance --db-instance-identifier %s --skip-final-snapshot"
show "RDS 스냅샷(수동)" "$(query aws rds describe-db-snapshots --snapshot-type manual --query "DBSnapshots[?starts_with(DBSnapshotIdentifier, '${P}')].DBSnapshotIdentifier" --output text)" \
  "aws rds delete-db-snapshot --db-snapshot-identifier %s"
show "S3 버킷" "$(query aws s3api list-buckets --query "Buckets[?starts_with(Name, '${P}-')${not_bucket}].Name" --output text)" \
  "aws s3 rb s3://%s --force   # state 버킷(${P}-${state_label}-*)은 마지막에. 버전 보관 버킷은 콘솔 '비우기'가 확실하다"
show "ECR 저장소" "$(query aws ecr describe-repositories --query "repositories[?starts_with(repositoryName, '${P}/')].repositoryName" --output text)" \
  "aws ecr delete-repository --force --repository-name %s"
show "비밀 값" "$(query aws secretsmanager list-secrets --include-planned-deletion --query "SecretList[?starts_with(Name, '${P}/')].Name" --output text)" \
  "aws secretsmanager delete-secret --force-delete-without-recovery --secret-id %s"
show "로그 그룹" "$(query aws logs describe-log-groups --query "logGroups[?contains(logGroupName, '${P}')].logGroupName" --output text)" \
  "aws logs delete-log-group --log-group-name %s"
show "ECS 클러스터" "$(query aws ecs list-clusters --query "clusterArns[?contains(@, '${P}')]" --output text)" \
  "aws ecs delete-cluster --cluster %s"
show "사전 점검 작업 정의" "$(query aws ecs list-task-definitions --family-prefix "${P}-precheck" --status ACTIVE --query 'taskDefinitionArns[]' --output text)" \
  "aws ecs deregister-task-definition --task-definition %s"
show "Lambda" "$(query aws lambda list-functions --query "Functions[?starts_with(FunctionName, '${P}')].FunctionName" --output text)" \
  "aws lambda delete-function --function-name %s"
show "스케줄" "$(query aws scheduler list-schedules --name-prefix "${P}" --query 'Schedules[].Name' --output text)" \
  "aws scheduler delete-schedule --name %s"
show "Neo4j EC2" "$(query aws ec2 describe-instances --filters "Name=tag:Name,Values=${P}-neo4j" "Name=instance-state-name,Values=pending,running,stopping,stopped" --query 'Reservations[].Instances[].InstanceId' --output text)" \
  "aws ec2 terminate-instances --instance-ids %s"
show "Neo4j 디스크" "$(query aws ec2 describe-volumes --filters "Name=tag:Component,Values=neo4j-central" --query 'Volumes[].VolumeId' --output text)" \
  "aws ec2 delete-volume --volume-id %s"
show "Neo4j 스냅샷" "$(query aws ec2 describe-snapshots --owner-ids self --filters "Name=tag:Component,Values=neo4j-central" --query 'Snapshots[].SnapshotId' --output text)" \
  "aws ec2 delete-snapshot --snapshot-id %s"
show "스냅샷 정책(DLM)" "$(query aws dlm get-lifecycle-policies --query "Policies[?Tags.Component=='neo4j-central'].PolicyId" --output text)" \
  "aws dlm delete-lifecycle-policy --policy-id %s"
show "VPC" "$(query aws ec2 describe-vpcs --filters "Name=tag:Name,Values=${P}" --query 'Vpcs[].VpcId' --output text)" \
  "aws ec2 delete-vpc --vpc-id %s   # 서브넷·보안 그룹·ENI를 먼저 지운다"
show "IAM 역할" "$(query aws iam list-roles --query "Roles[?starts_with(RoleName, '${P}-')${not_role}].RoleName" --output text)" \
  "aws iam delete-role --role-name %s   # 붙은 정책을 먼저 뗀다"
show "CloudTrail 추적" "$(query aws cloudtrail describe-trails --query "trailList[?starts_with(Name, '${P}')].Name" --output text)" \
  "aws cloudtrail delete-trail --name %s"
# --path-prefix /service-role/은 Git Bash가 C:/Program Files/Git/...로 바꿔 오류가 나고 PASS로 보였다(12/20). 이름으로만 찾는다
show "Access Analyzer 역할" "$(query aws iam list-roles --query "Roles[?RoleName=='AccessAnalyzerMonitorServiceRole_${P}'].RoleName" --output text)" \
  "aws iam delete-role-policy --role-name %s --policy-name read-precheck-trail && aws iam delete-role --role-name %s"

if [ "$DRY_RUN" -eq 0 ]; then
  keys=""
  for k in $(aws kms list-aliases --query "Aliases[?starts_with(AliasName, 'alias/${P}')].TargetKeyId" --output text); do
    [ "$(aws kms describe-key --key-id "$k" --query KeyMetadata.KeyState --output text)" = "PendingDeletion" ] || keys="${keys} ${k}"
  done
  show "KMS 키(삭제 대기 아님)" "${keys# }" "aws kms schedule-key-deletion --key-id %s --pending-window-in-days 7"
else
  run aws kms list-aliases --query "Aliases[?starts_with(AliasName, 'alias/${P}')]"
  result "남은 자원" SKIP "dry-run"
fi

if [ "$ENV_NAME" = "precheck" ]; then
  result "운영용(남겨 둔다)" SKIP "${P}-tfstate-* 버킷, ${P}-github-* 역할은 확인 대상이 아니다. 지우지 않는다"
fi

write_results "leftovers.md"
[ "$DRY_RUN" -eq 1 ] && exit 0
if [ "$found" -eq 1 ]; then
  log "남은 자원이 있다. 위 명령은 사람이 확인하고 실행한다."
  exit 1
fi
log "남은 유료 자원 없음. 서명 KMS 키는 7일 뒤 지워진다(삭제 대기 중에는 요금이 없다는 것은 AWS 요금 페이지에서 확인한다)."
