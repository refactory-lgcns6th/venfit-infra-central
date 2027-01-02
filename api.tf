# 배포 API: 고객사 동기화 작업(mirror)이 부른다.
#   GET  /manifest : 고객사 키 확인 -> 서명된 배포 묶음 목록의 5분짜리 S3 서명 URL
#   GET  /files    : 목록에 있는 파일의 5분짜리 S3 서명 URL
#   POST /signals  : 관리자가 동의한 입고 신호를 bundle 버킷 signals/<customer_ref>/<받은 날>/ 에 쓴다
#   POST /signals/consent : 신호 제공 동의·철회를 consent/ 에 쓴다. 형식은 README "배포 API 경로"
# VPC 밖에 두고 S3에만 쓴다(작업 지시 v11). 중앙 DB에는 수집 배치가 넣는다. 묶음 서명(kms:Sign)도 배치만 한다.
# 실제 코드는 venfit-central의 api/에 두고, 그 CI가 함수 코드를 갱신한다(역할: bootstrap/app_deploy.tf. 함수 이름을 바꾸면 거기도 바꾼다).
# 여기 lambda/ 폴더의 코드는 처음 만들 때 넣는 자리 채움용이다.
data "archive_file" "distribution_api" {
  type        = "zip"
  source_dir  = "${path.module}/lambda/distribution_api"
  output_path = "${path.module}/.build/distribution_api.zip"
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "distribution_api" {
  name               = "${local.name}-distribution-api"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "distribution_api_logs" {
  role       = aws_iam_role.distribution_api.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "aws_iam_policy_document" "distribution_api" {
  # 묶음은 읽기만. signals/ 는 읽지 못한다. 목록 조회(ListBucket)가 없어 없는 파일도 404가 아니라 403으로 보인다
  statement {
    sid     = "ReadBundles"
    actions = ["s3:GetObject"]
    resources = [for p in ["manifest.json", "vendor/*", "graph/*", "schema/*", "term_embedding/*"] :
    "${aws_s3_bucket.this["bundle"].arn}/${p}"]
  }
  statement {
    sid       = "WriteSignalsAndConsent"
    actions   = ["s3:PutObject"]
    resources = [for p in ["signals/*", "consent/*"] : "${aws_s3_bucket.this["bundle"].arn}/${p}"]
  }
  # 같은 request_id가 다시 오면 저장된 내용과 비교해 같은 결과(202)나 409를 준다
  statement {
    sid       = "CompareConsent"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.this["bundle"].arn}/consent/*"]
  }
  statement {
    sid       = "ReadCustomerSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.customer_keys.arn, aws_secretsmanager_secret.customer_ref_hmac.arn]
  }
}

resource "aws_iam_role_policy" "distribution_api" {
  name   = "distribution-api"
  role   = aws_iam_role.distribution_api.id
  policy = data.aws_iam_policy_document.distribution_api.json
}

resource "aws_cloudwatch_log_group" "distribution_api" { # nosemgrep: aws-cloudwatch-log-group-unencrypted
  name              = "/aws/lambda/${local.name}-distribution-api"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_function" "distribution_api" { # nosemgrep: aws-lambda-x-ray-tracing-not-active
  function_name = "${local.name}-distribution-api"
  role          = aws_iam_role.distribution_api.arn
  runtime       = "python3.12"
  handler       = "handler.handler"
  architectures = ["arm64"]
  timeout       = 30 # 신호는 요청마다 파일 하나만 쓴다. S3나 Secrets Manager 응답이 늦을 때를 위한 여유다
  memory_size   = 256

  filename         = data.archive_file.distribution_api.output_path
  source_code_hash = data.archive_file.distribution_api.output_base64sha256

  environment { # nosemgrep: aws-lambda-environment-unencrypted
    variables = {
      BUNDLE_BUCKET            = aws_s3_bucket.this["bundle"].bucket
      CUSTOMER_KEYS_SECRET     = aws_secretsmanager_secret.customer_keys.arn
      CUSTOMER_REF_HMAC_SECRET = aws_secretsmanager_secret.customer_ref_hmac.arn
      URL_TTL_SECONDS          = "300"
      SIGNING_KEY_ID           = aws_kms_key.bundle_signing.arn
      SIGNALS_PREFIX           = "signals/"
      CONSENT_PREFIX           = "consent/"
    }
  }

  depends_on = [aws_cloudwatch_log_group.distribution_api]

  lifecycle {
    # 실제 코드는 앱 CI가 올리므로 Terraform이 되돌리지 않게 한다
    ignore_changes = [filename, source_code_hash]
  }
}

# 인증은 함수 안에서 고객사 키로 한다(함수 URL 자체는 AWS 서명 없이 HTTPS로 받음)
resource "aws_lambda_function_url" "distribution_api" {
  function_name      = aws_lambda_function.distribution_api.function_name
  authorization_type = "NONE"
}

# 2025년 10월부터 새 함수 URL은 lambda:InvokeFunctionUrl과 lambda:InvokeFunction 두 권한이 모두 있어야 불린다.
# InvokeFunctionUrl은 함수 URL을 만들 때 붙지만 InvokeFunction은 따로 붙여야 한다(12/20 사전 점검에서 403).
# 조건(lambda:InvokedViaFunctionUrl)으로 함수 URL을 거칠 때만 허용한다. 직접 Invoke API로는 못 부른다.
resource "aws_lambda_permission" "distribution_api_via_url" {
  statement_id             = "VenfitInvokeViaFunctionUrl"
  action                   = "lambda:InvokeFunction"
  function_name            = aws_lambda_function.distribution_api.function_name
  principal                = "*"
  invoked_via_function_url = true
}
