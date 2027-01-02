# raw    : 크롤링·공공데이터 원문 (업체 x URL 최신본 + 직전본 30일)
# bundle : 고객사에 내려줄 Parquet 배포 묶음 (스냅샷 + 변경분 + 서명)
#          signals/<customer_ref>/<받은 날>/ 에는 고객사가 올린 승인 신호를 둔다. 1년 뒤 삭제(고객사 감사 로그와 같음)
#          consent/<request_id>.json 에는 동의·철회 기록을 둔다. 증빙이라 지우는 규칙을 두지 않는다
#          vendor/, graph/, term_embedding/, schema/ 에는 묶음 파일을 두고 서명한 manifest.json 하나로 묶는다(README "manifest.json 형식 v2")
locals {
  buckets = {
    raw    = "${local.name}-raw-${local.account_id}"
    bundle = "${local.name}-bundle-${local.account_id}"
  }
}

resource "aws_s3_bucket" "this" {
  for_each = local.buckets
  bucket   = each.value

  # 사전 점검에서만 true: 객체(버전 포함)가 있어도 지운다
  force_destroy = var.force_destroy_data
}

resource "aws_s3_bucket_public_access_block" "this" {
  for_each = aws_s3_bucket.this
  bucket   = each.value.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  for_each = aws_s3_bucket.this
  bucket   = each.value.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  for_each = aws_s3_bucket.this
  bucket   = each.value.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_versioning" "raw" {
  bucket = aws_s3_bucket.this["raw"].id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "raw" {
  bucket     = aws_s3_bucket.this["raw"].id
  depends_on = [aws_s3_bucket_versioning.raw]

  rule {
    id     = "keep-previous-30-days"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "bundle" {
  bucket = aws_s3_bucket.this["bundle"].id

  rule {
    id     = "expire-old-deltas"
    status = "Enabled"
    filter {
      prefix = "deltas/"
    }
    expiration {
      days = 90
    }
  }

  rule {
    id     = "expire-signals"
    status = "Enabled"
    filter {
      prefix = "signals/"
    }
    expiration {
      days = 365
    }
  }

  # 완성된 파일은 지우지 않는다. 배치가 중간에 꺼져 취소하지 못한 조각만 지운다
  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}
