# ---------- 사전 점검 전용: CloudTrail 추적 + Access Analyzer 정책 생성 역할 ----------
# create_precheck_trail = true 일 때만 만든다(scripts/precheck/10_bootstrap.sh가 사전 점검에서 켠다).
# bootstrap에서 먼저 만들어 state 버킷·본체 apply 전 작업까지 기록되게 한다.
# 80_permissions.sh가 이 추적과 역할로 실제 쓴 권한을 뽑고, 99_leftovers.sh가 false로 다시 apply해 지운다.
# 버킷은 같은 날 지우므로 force_destroy = true. 본 배포 계정에서는 만들지 않는다(기본 false).
# 권한 근거: IAM 사용 설명서 "IAM Access Analyzer policy generation"(서비스 역할 신뢰·권한 정책 예시)

variable "create_precheck_trail" {
  description = "사전 점검 전용 CloudTrail 추적(S3)과 Access Analyzer 정책 생성 역할을 만든다"
  type        = bool
  default     = false
}

locals {
  precheck_trail_name = "${var.name}-precheck-trail"
  precheck_trail_arn  = "arn:aws:cloudtrail:${var.region}:${data.aws_caller_identity.current.account_id}:trail/${local.precheck_trail_name}"
}

resource "aws_s3_bucket" "precheck_trail" {
  count         = var.create_precheck_trail ? 1 : 0
  bucket        = "${var.name}-precheck-trail-${data.aws_caller_identity.current.account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "precheck_trail" {
  count                   = var.create_precheck_trail ? 1 : 0
  bucket                  = aws_s3_bucket.precheck_trail[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "precheck_trail" {
  count  = var.create_precheck_trail ? 1 : 0
  bucket = aws_s3_bucket.precheck_trail[0].id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "precheck_trail" {
  count  = var.create_precheck_trail ? 1 : 0
  bucket = aws_s3_bucket.precheck_trail[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# CloudTrail이 이 추적 이름으로만 쓸 수 있게 한다(aws:SourceArn)
data "aws_iam_policy_document" "precheck_trail_bucket" {
  count = var.create_precheck_trail ? 1 : 0

  statement {
    sid       = "AWSCloudTrailAclCheck"
    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.precheck_trail[0].arn]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.precheck_trail_arn]
    }
  }

  statement {
    sid       = "AWSCloudTrailWrite"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.precheck_trail[0].arn}/AWSLogs/${data.aws_caller_identity.current.account_id}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.precheck_trail_arn]
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.precheck_trail[0].arn, "${aws_s3_bucket.precheck_trail[0].arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "precheck_trail" {
  count  = var.create_precheck_trail ? 1 : 0
  bucket = aws_s3_bucket.precheck_trail[0].id
  policy = data.aws_iam_policy_document.precheck_trail_bucket[0].json

  depends_on = [aws_s3_bucket_public_access_block.precheck_trail]
}

# 모든 리전 + 글로벌 서비스(IAM 등) 관리 이벤트. 데이터 이벤트(S3 객체 등)는 기록하지 않는다
resource "aws_cloudtrail" "precheck" { # nosemgrep: aws-cloudtrail-encrypted-with-cmk
  count                         = var.create_precheck_trail ? 1 : 0
  name                          = local.precheck_trail_name
  s3_bucket_name                = aws_s3_bucket.precheck_trail[0].id
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true

  depends_on = [aws_s3_bucket_policy.precheck_trail]
}

# Access Analyzer가 추적 로그를 읽어 정책을 만들 때 맡는 서비스 역할
data "aws_iam_policy_document" "access_analyzer_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["access-analyzer.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "access_analyzer" {
  count              = var.create_precheck_trail ? 1 : 0
  name               = "AccessAnalyzerMonitorServiceRole_${var.name}"
  path               = "/service-role/"
  assume_role_policy = data.aws_iam_policy_document.access_analyzer_trust.json
}

data "aws_iam_policy_document" "access_analyzer" {
  count = var.create_precheck_trail ? 1 : 0

  statement {
    actions   = ["cloudtrail:GetTrail"]
    resources = ["*"]
  }
  statement {
    actions   = ["iam:GetServiceLastAccessedDetails", "iam:GenerateServiceLastAccessedDetails"]
    resources = ["*"]
  }
  statement {
    actions   = ["s3:GetObject", "s3:ListBucket"]
    resources = [aws_s3_bucket.precheck_trail[0].arn, "${aws_s3_bucket.precheck_trail[0].arn}/*"]
  }
}

resource "aws_iam_role_policy" "access_analyzer" {
  count  = var.create_precheck_trail ? 1 : 0
  name   = "read-precheck-trail"
  role   = aws_iam_role.access_analyzer[0].id
  policy = data.aws_iam_policy_document.access_analyzer[0].json
}

output "precheck_trail_arn" {
  description = "사전 점검 추적 ARN (80_permissions.sh의 TRAIL_ARN 기본값)"
  value       = one(aws_cloudtrail.precheck[*].arn)
}

output "access_analyzer_role_arn" {
  description = "Access Analyzer 정책 생성 서비스 역할 ARN (80_permissions.sh의 ACCESS_ANALYZER_ROLE 기본값)"
  value       = one(aws_iam_role.access_analyzer[*].arn)
}
