# 계정마다 맨 처음 한 번, 노트북에서 로컬 state로 실행한다.
# 사전 점검(개인 계정, 하루)은 create_github_roles = false 로 state 버킷만 만든다.
#   cd bootstrap && terraform init && terraform apply -var aws_profile=venfit-central
# 만드는 것
#   1) Terraform state 버킷 (S3 잠금 파일 사용, DynamoDB 필요 없음)
#   2) GitHub OIDC 공급자
#   3) 역할 3개: plan(읽기 전용, PR에서) / apply(main 병합 후, Environment 승인 필요)
#      / 앱 배포(app_deploy.tf, venfit-central main에서만. 함수 코드와 이미지 올리기만)
terraform {
  required_version = ">= 1.10.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }
}

variable "region" {
  type    = string
  default = "ap-northeast-2"
}

variable "aws_profile" {
  type    = string
  default = ""
}

variable "github_repo" {
  description = "이 인프라를 배포하는 레포(태그용). 신뢰 조건은 github_subject_prefix를 쓴다"
  type        = string
  default     = "refactory-lgcns6th/venfit-infra-central"
}

# 2026-07-15 이후에 만든 레포는 OIDC sub에 소유자·레포 ID가 붙는다(repo:소유자@ID/레포@ID:...).
# 레포를 새로 만들거나 옮기면 아래 명령의 sub_claim_prefix로 바꾼다. 형식이 다르면 역할을 못 쓴다.
#   gh api repos/<소유자>/<레포>/actions/oidc/customization/sub
variable "github_subject_prefix" {
  description = "plan·apply 역할이 믿는 레포의 OIDC sub 앞부분"
  type        = string
  default     = "repo:refactory-lgcns6th@356102277/venfit-infra-central@1482248079"

  validation {
    condition     = can(regex("^repo:[^/:*?]+/[^/:*?]+$", var.github_subject_prefix))
    error_message = "repo:소유자/레포 형식이어야 한다. 와일드카드(*, ?)는 쓸 수 없다."
  }
}

variable "github_environment" {
  description = "apply를 허용할 GitHub Environment 이름"
  type        = string
  default     = "central"
}

variable "name" {
  type    = string
  default = "venfit-central"
}

variable "state_bucket_label" {
  description = "state 버킷 이름 가운데 부분(<name>-<label>-<계정 ID>). 사전 점검은 precheck-tfstate를 넘겨 운영 버킷과 나눈다"
  type        = string
  default     = "tfstate"

  validation {
    condition     = contains(["tfstate", "precheck-tfstate"], var.state_bucket_label)
    error_message = "tfstate(운영) 또는 precheck-tfstate(사전 점검)만 쓴다."
  }
}

variable "create_github_roles" {
  description = "GitHub OIDC 공급자와 plan·apply 역할을 만들지. 사전 점검처럼 노트북에서만 apply 하는 계정이면 false(state 버킷만)"
  type        = bool
  default     = true
}

variable "create_oidc_provider" {
  description = "계정에 GitHub OIDC 공급자가 이미 있으면 false"
  type        = bool
  default     = true
}

provider "aws" {
  region  = var.region
  profile = var.aws_profile != "" ? var.aws_profile : null
  default_tags {
    tags = { Project = "venfit", ManagedBy = "terraform-bootstrap", Repo = var.github_repo }
  }
}

data "aws_caller_identity" "current" {}

# ---------- state 버킷 ----------
resource "aws_s3_bucket" "tfstate" {
  bucket = "${var.name}-${var.state_bucket_label}-${data.aws_caller_identity.current.account_id}"
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ---------- GitHub OIDC ----------
locals {
  make_oidc = var.create_github_roles && var.create_oidc_provider
  find_oidc = var.create_github_roles && !var.create_oidc_provider
}

resource "aws_iam_openid_connect_provider" "github" {
  count           = local.make_oidc ? 1 : 0
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = local.find_oidc ? 1 : 0
  url   = "https://token.actions.githubusercontent.com"
}

locals {
  oidc_arn = local.make_oidc ? aws_iam_openid_connect_provider.github[0].arn : (local.find_oidc ? data.aws_iam_openid_connect_provider.github[0].arn : "")
}

# plan: 이 레포의 PR과 main에서만
data "aws_iam_policy_document" "plan_trust" {
  count = var.create_github_roles ? 1 : 0

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values = [
        "${var.github_subject_prefix}:pull_request",
        "${var.github_subject_prefix}:ref:refs/heads/main",
      ]
    }
  }
}

# apply: 이 레포의 지정 Environment(승인 거친 작업)에서만
data "aws_iam_policy_document" "apply_trust" {
  count = var.create_github_roles ? 1 : 0

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${var.github_subject_prefix}:environment:${var.github_environment}"]
    }
  }
}

resource "aws_iam_role" "plan" {
  count = var.create_github_roles ? 1 : 0

  name                 = "${var.name}-github-plan"
  assume_role_policy   = data.aws_iam_policy_document.plan_trust[0].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "plan_readonly" {
  count = var.create_github_roles ? 1 : 0

  role       = aws_iam_role.plan[0].name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# plan도 state 잠금 파일을 써야 해서 state 버킷 쓰기 권한이 필요하다
data "aws_iam_policy_document" "state_rw" {
  count = var.create_github_roles ? 1 : 0

  statement {
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.tfstate.arn]
  }
  statement {
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/*"]
  }
}

resource "aws_iam_role_policy" "plan_state" {
  count = var.create_github_roles ? 1 : 0

  name   = "tfstate"
  role   = aws_iam_role.plan[0].id
  policy = data.aws_iam_policy_document.state_rw[0].json
}

resource "aws_iam_role" "apply" {
  count = var.create_github_roles ? 1 : 0

  name                 = "${var.name}-github-apply"
  assume_role_policy   = data.aws_iam_policy_document.apply_trust[0].json
  max_session_duration = 3600
}

# 처음엔 넓게 시작하고, 자원이 정해지면 필요한 서비스만 남기도록 줄인다
resource "aws_iam_role_policy_attachment" "apply_admin" {
  count = var.create_github_roles ? 1 : 0

  role       = aws_iam_role.apply[0].name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

output "state_bucket" {
  value = aws_s3_bucket.tfstate.bucket
}

output "plan_role_arn" {
  description = "GitHub Secret AWS_PLAN_ROLE_ARN 에 넣는다"
  value       = one(aws_iam_role.plan[*].arn)
}

output "apply_role_arn" {
  description = "GitHub Environment Secret AWS_APPLY_ROLE_ARN 에 넣는다"
  value       = one(aws_iam_role.apply[*].arn)
}

# create_github_roles에 count를 붙이면서 주소가 바뀌었다. 이미 만든 역할을 지우고 다시 만들지 않게 한다.
moved {
  from = aws_iam_role.plan
  to   = aws_iam_role.plan[0]
}

moved {
  from = aws_iam_role.apply
  to   = aws_iam_role.apply[0]
}

moved {
  from = aws_iam_role_policy_attachment.plan_readonly
  to   = aws_iam_role_policy_attachment.plan_readonly[0]
}

moved {
  from = aws_iam_role_policy.plan_state
  to   = aws_iam_role_policy.plan_state[0]
}

moved {
  from = aws_iam_role_policy_attachment.apply_admin
  to   = aws_iam_role_policy_attachment.apply_admin[0]
}
