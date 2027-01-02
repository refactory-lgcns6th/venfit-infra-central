# shellcheck shell=bash
# 사전 점검 스크립트 공통 함수. 각 스크립트가 source 한다.
#
# 옵션(모든 스크립트 공통)
#   --env <이름>   환경: precheck(사전 점검, 기본) | prod(벤핏 운영 계정)
#   --dry-run      실행할 명령만 출력한다. AWS·클러스터에 접속하지 않는다
#   --yes          "이 계정이 맞습니까?" 확인을 건너뛴다(자동 실행용, 사람이 쓸 때는 쓰지 않는다)
# 환경 변수
#   AWS_PROFILE    쓸 AWS 프로필(필수, dry-run 제외)
#   AWS_REGION     기본 ap-northeast-2

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export AWS_REGION="${AWS_REGION:-ap-northeast-2}"
export AWS_PAGER=""
ENV_NAME="precheck"
DRY_RUN=0
ASSUME_YES=0
# 다른 스크립트가 쓰는 값
# shellcheck disable=SC2034
NAME_PREFIX="venfit-central"
# Windows의 python3는 Store 설치 안내(앱 실행 별칭)일 수 있어 실행해 보고 고른다(3.8 이상)
PY=python3
for _c in python3 python py; do
  if "$_c" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' >/dev/null 2>&1; then PY="$_c"; break; fi
done
unset _c

# Windows용 aws.exe는 줄 끝에 \r을 붙인다("allowed\r" != "allowed"). Git Bash에서만 출력에서 지운다.
case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*)
    aws() {
      local _out _rc
      _out=$(command aws "$@") && _rc=0 || _rc=$?
      [ -n "$_out" ] && printf '%s\n' "${_out//$'\r'/}"
      return "$_rc"
    } ;;
esac

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --env) ENV_NAME="${2:?--env 다음에 이름이 필요하다}"; shift 2 ;;
      --dry-run) DRY_RUN=1; shift ;;
      --yes) ASSUME_YES=1; shift ;;
      -h|--help) sed -n '2,12p' "${BASH_SOURCE[1]}"; exit 0 ;;
      *) echo "모르는 옵션: $1" >&2; exit 2 ;;
    esac
  done
  case "$ENV_NAME" in
    precheck|prod) ;;
    *) echo "--env는 precheck 또는 prod" >&2; exit 2 ;;
  esac
  # shellcheck disable=SC2034
  VAR_FILE="envs/${ENV_NAME}.tfvars"
  # shellcheck disable=SC2034
  BACKEND_FILE="backend.${ENV_NAME}.hcl"
  RESULTS_DIR="${REPO_ROOT}/precheck-results/${ENV_NAME}"
  if [ "$DRY_RUN" -eq 0 ]; then mkdir -p "$RESULTS_DIR"; fi
}

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }

# 바꾸는 명령: dry-run이면 출력만 한다
run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '[dry-run]'; printf ' %q' "$@"; printf '\n'
  else
    "$@"
  fi
}

# 조회 명령: dry-run이면 출력하고 자리 값을 돌려준다
query() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '[dry-run]' >&2; printf ' %q' "$@" >&2; printf '\n' >&2
    printf 'DRY_RUN'
  else
    "$@"
  fi
}

# 사전 점검 지우기 값. 비밀 값 복구 기간 등은 apply 때 state에 들어간 값으로 지우므로 apply 전에 확인한다.
# 복구 기간이 0이 아니면 지운 비밀 값이 삭제 대기(기본 30일)로 남아 같은 이름으로 다시 만들 수 없다.
WIPE_VALUES=(
  'db_deletion_protection *= *false'
  'db_skip_final_snapshot *= *true'
  'force_destroy_data *= *true'
  'secret_recovery_window_days *= *0'
)

# 사전 점검이면 envs/precheck.tfvars에 지우기 값이 정확히 들어 있는지 본다. 없으면 멈춘다.
require_wipe_values() {
  [ "$ENV_NAME" = "precheck" ] || return 0
  [ "$DRY_RUN" -eq 0 ] || { echo "[dry-run] ${VAR_FILE} 지우기 값 확인: ${WIPE_VALUES[*]}"; return 0; }
  local k missing=0
  for k in "${WIPE_VALUES[@]}"; do
    if ! grep -Eq "^[[:space:]]*${k}[[:space:]]*(#.*)?$" "$VAR_FILE"; then
      echo "${VAR_FILE}에 '${k}'가 없다." >&2
      missing=1
    fi
  done
  [ "$missing" -eq 0 ] || { echo "envs/precheck.tfvars.example의 \"같은 날 지우고 다시 만들기\" 값을 그대로 넣는다." >&2; exit 1; }
}

# 사전 점검이면 이 레포 이름으로 시작하는 삭제 대기 비밀 값을 바로 지운다(같은 이름으로 곧바로 다시 만들 수 있게).
purge_planned_secrets() {
  [ "$ENV_NAME" = "precheck" ] || return 0
  local ids s
  ids=$(query aws secretsmanager list-secrets --include-planned-deletion \
    --query "SecretList[?starts_with(Name, '${NAME_PREFIX}/')].Name" --output text)
  for s in $ids; do
    case "$s" in DRY_RUN|None) continue ;; esac
    run aws secretsmanager delete-secret --force-delete-without-recovery --secret-id "$s" --query Name --output text
  done
}

# terraform output 값(문자열). dry-run이면 자리 값
tf_out() {
  if [ "$DRY_RUN" -eq 1 ]; then printf 'DRY_RUN_%s' "$1"; return; fi
  terraform -chdir="$REPO_ROOT" output -raw "$1"
}

# bootstrap 출력(작업 공간 = 환경). 값이 없으면 빈 문자열: boot_out <이름>
boot_out() {
  if [ "$DRY_RUN" -eq 1 ]; then printf 'DRY_RUN_%s' "$1"; return; fi
  TF_WORKSPACE="$ENV_NAME" terraform -chdir="${REPO_ROOT}/bootstrap" output -raw "$1" 2>/dev/null || true
}

# terraform output JSON에서 키 하나
tf_out_key() {
  if [ "$DRY_RUN" -eq 1 ]; then printf 'DRY_RUN_%s_%s' "$1" "$2"; return; fi
  terraform -chdir="$REPO_ROOT" output -json "$1" | "$PY" -c 'import json,sys; print(json.load(sys.stdin)[sys.argv[1]])' "$2"
}

# ---------- 운영과 사전 점검 나누기 ----------
# 사전 점검과 운영이 같은 계정을 쓴다. 운영 bootstrap이 만든 state 버킷(venfit-central-tfstate-*)과
# GitHub 역할(venfit-central-github-*)은 사전 점검이 만들지도, 쓰지도, 지우라고 안내하지도 않는다.
prod_state_bucket() { printf '%s-tfstate-%s' "$NAME_PREFIX" "$ACCOUNT_ID"; }
precheck_state_bucket() { printf '%s-precheck-tfstate-%s' "$NAME_PREFIX" "$ACCOUNT_ID"; }

# bootstrap에 넘기는 사전 점검 값(10_bootstrap, 99_leftovers가 같이 쓴다)
# shellcheck disable=SC2034
PRECHECK_BOOT_VARS=(-var create_github_roles=false -var state_bucket_label=precheck-tfstate)

# backend.precheck.hcl이 사전 점검 버킷을 가리키는지 본다. 아니면 멈춘다(옛 파일은 운영 버킷·운영 키를 가리킨다).
require_precheck_backend() {
  [ "$ENV_NAME" = "precheck" ] || return 0
  local want; want=$(precheck_state_bucket)
  if [ "$DRY_RUN" -eq 1 ]; then echo "[dry-run] ${BACKEND_FILE}의 bucket이 ${want}인지 확인"; return 0; fi
  grep -Eq "^[[:space:]]*bucket[[:space:]]*=[[:space:]]*\"${want}\"[[:space:]]*$" "${REPO_ROOT}/${BACKEND_FILE}" 2>/dev/null || {
    echo "${BACKEND_FILE}이 없거나 사전 점검 state 버킷(${want})을 가리키지 않는다. 10_bootstrap.sh를 먼저 돌린다." >&2; exit 1; }
}

# 운영 중앙이 이 계정에 떠 있으면 멈춘다. 본체 자원 이름(venfit-central-*)이 같아 섞인다.
# 운영 state의 자원 개수만 센다(내용은 출력하지 않는다). 확인하지 못해도 멈춘다.
require_no_prod_stack() {
  [ "$ENV_NAME" = "precheck" ] || return 0
  local b key="central/terraform.tfstate" out n
  b=$(prod_state_bucket)
  if [ "$DRY_RUN" -eq 1 ]; then echo "[dry-run] s3://${b}/${key}에 운영 자원이 없는지 확인"; return 0; fi
  if ! out=$(aws s3api head-object --bucket "$b" --key "$key" --query ContentLength --output text 2>&1); then
    case "$out" in *"(404)"*) return 0 ;; esac
    echo "운영 state를 확인하지 못했다: ${out}" >&2; exit 1
  fi
  n=$(aws s3 cp "s3://${b}/${key}" - | "$PY" -c 'import json,sys; print(sum(r.get("mode")=="managed" for r in json.load(sys.stdin)["resources"]))') || n=""
  [ "$n" = "0" ] || { echo "운영 중앙이 이 계정에 떠 있다(자원 ${n:-확인 실패}). 이름이 같아 사전 점검을 할 수 없다." >&2; exit 1; }
}

# 프로필과 계정 ID를 보여 주고 확인을 받는다
confirm_account() {
  if [ "$DRY_RUN" -eq 1 ]; then
    log "dry-run: 환경 ${ENV_NAME}, 프로필 ${AWS_PROFILE:-<없음>}, 계정 확인은 건너뛴다"
    ACCOUNT_ID="DRY_RUN_ACCOUNT"
    return
  fi
  : "${AWS_PROFILE:?AWS_PROFILE을 지정한다. 예: AWS_PROFILE=precheck make precheck-preflight}"
  local arn
  arn=$(aws sts get-caller-identity --query Arn --output text) || { echo "자격 증명을 읽지 못했다" >&2; exit 1; }
  ACCOUNT_ID=$(printf '%s' "$arn" | cut -d: -f5)
  case "$arn" in *:root) echo "루트 계정 자격 증명이다. IAM 사용자로 바꾼다." >&2; exit 1 ;; esac
  echo "=================================================="
  echo " 환경      : ${ENV_NAME}"
  echo " AWS_PROFILE: ${AWS_PROFILE}"
  echo " 계정 ID   : ${ACCOUNT_ID}"
  echo " 주체      : ${arn}"
  echo " 리전      : ${AWS_REGION}"
  echo "=================================================="
  if [ "$ASSUME_YES" -eq 1 ]; then return; fi
  local ans
  read -r -p "이 계정이 맞습니까? 맞으면 yes 입력: " ans
  [ "$ans" = "yes" ] || { echo "멈춘다." >&2; exit 1; }
}

# 사람 확인(apply·destroy 같은 큰 변경 전)
confirm() {
  if [ "$DRY_RUN" -eq 1 ] || [ "$ASSUME_YES" -eq 1 ]; then return; fi
  local ans
  read -r -p "$1 계속하려면 yes 입력: " ans
  [ "$ans" = "yes" ] || { echo "멈춘다." >&2; exit 1; }
}

# 결과 표: result <항목> <PASS|FAIL|SKIP> <설명>
RESULT_ROWS=()
FAILS=0
result() {
  RESULT_ROWS+=("| $1 | $2 | $3 |")
  [ "$2" = "FAIL" ] && FAILS=$((FAILS + 1))
  printf '%-5s %s: %s\n' "$2" "$1" "$3"
}

# 결과 표를 출력하고 파일로 남긴다
write_results() { # $1 파일 이름
  local table
  table=$(
    echo "| 항목 | 결과 | 설명 |"
    echo "|---|---|---|"
    if [ "${#RESULT_ROWS[@]}" -gt 0 ]; then printf '%s\n' "${RESULT_ROWS[@]}"; fi
  )
  echo
  printf '%s\n' "$table"
  if [ "$DRY_RUN" -eq 0 ]; then
    printf '%s\n' "$table" > "${RESULTS_DIR}/$1"
    log "결과: ${RESULTS_DIR}/$1"
  fi
}

# 파일의 __이름__ 자리를 값으로 바꿔 출력한다: render <파일> 이름=값 ...
render() {
  local f="$1"; shift
  local s
  s=$(cat "$f")
  local kv
  for kv in "$@"; do
    s=${s//__${kv%%=*}__/${kv#*=}}
  done
  printf '%s\n' "$s"
}
