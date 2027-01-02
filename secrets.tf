# 비밀 값은 자리만 만든다. 묶음 서명 키는 kms.tf(KMS 비대칭 키)에 있다.
# 값은 콘솔이나 CLI로 넣는다(코드·state에 남기지 않음).
#   aws secretsmanager put-secret-value --secret-id venfit-central/public-api-keys --secret-string '{"data_go_kr":"..."}'
resource "aws_secretsmanager_secret" "public_api_keys" { # nosemgrep: aws-secretsmanager-secret-unencrypted
  name        = "${local.name}/public-api-keys"
  description = "공공데이터포털·국세청 등 수집용 API 키"

  recovery_window_in_days = var.secret_recovery_window_days
}

resource "aws_secretsmanager_secret" "customer_keys" { # nosemgrep: aws-secretsmanager-secret-unencrypted
  name        = "${local.name}/customer-keys"
  description = "배포 API를 부르는 고객사별 키 (고객사ID -> 키 해시)"

  recovery_window_in_days = var.secret_recovery_window_days
}

# 신호를 저장할 때 고객사 ID 대신 쓰는 가명(customer_ref)의 HMAC 키(작업 지시 v11). 배포 API Lambda만 읽고 밖으로 내보내지 않는다.
# 바꾸지 않는다(교체 일정 없음): 바꾸면 같은 고객사가 다른 고객사로 보여 "서로 다른 고객사 3곳" 판정이 틀린다.
# 값은 Terraform이 만들어 state에도 남는다(state 버킷은 암호화·비공개). 출력하지 않는다.
resource "random_password" "customer_ref_hmac" {
  length  = 64
  special = false
}

resource "aws_secretsmanager_secret" "customer_ref_hmac" { # nosemgrep: aws-secretsmanager-secret-unencrypted
  name        = "${local.name}/customer-ref-hmac"
  description = "신호의 고객사 가명(customer_ref)을 만드는 HMAC 키. 바꾸지 않는다"

  recovery_window_in_days = var.secret_recovery_window_days
}

resource "aws_secretsmanager_secret_version" "customer_ref_hmac" {
  secret_id     = aws_secretsmanager_secret.customer_ref_hmac.id
  secret_string = random_password.customer_ref_hmac.result
}
