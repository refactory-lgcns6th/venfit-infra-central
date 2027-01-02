# 배포 묶음 서명 키 (KMS 비대칭 키, ECC_NIST_P256 / ECDSA_SHA_256)
# 비밀 키는 KMS 밖으로 나오지 않는다. 고객사는 공개키로 manifest 서명을 확인한다.
# 키 정책
#   - 계정 관리자: 키 관리만 (서명은 못 함)
#   - 수집 배치 작업 역할: kms:Sign, kms:Verify 만 (변경분을 만들기 전에 직전 manifest의 서명을 확인한다)
#   - 배포 API Lambda: kms:GetPublicKey 만
# 같은 계정 역할이라 키 정책만으로 권한이 생긴다. 역할 정책에 따로 넣지 않는다.
data "aws_iam_policy_document" "bundle_signing_key" {
  statement {
    sid = "KeyAdministration"
    actions = [
      "kms:Create*",
      "kms:Describe*",
      "kms:Enable*",
      "kms:List*",
      "kms:Put*",
      "kms:Update*",
      "kms:Revoke*",
      "kms:Disable*",
      "kms:Get*",
      "kms:Delete*",
      "kms:TagResource",
      "kms:UntagResource",
      "kms:ScheduleKeyDeletion",
      "kms:CancelKeyDeletion",
    ]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.account_id}:root"]
    }
  }

  statement {
    sid       = "CollectorSignAndVerify"
    actions   = ["kms:Sign", "kms:Verify"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.collector_task.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "kms:SigningAlgorithm"
      values   = ["ECDSA_SHA_256"]
    }
  }

  statement {
    sid       = "DistributionApiPublicKeyOnly"
    actions   = ["kms:GetPublicKey"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.distribution_api.arn]
    }
  }
}

resource "aws_kms_key" "bundle_signing" { # nosemgrep: aws-kms-no-rotation
  description              = "배포 묶음(manifest) 서명 키"
  customer_master_key_spec = "ECC_NIST_P256"
  key_usage                = "SIGN_VERIFY"
  deletion_window_in_days  = 7
  policy                   = data.aws_iam_policy_document.bundle_signing_key.json
}

resource "aws_kms_alias" "bundle_signing" {
  name          = "alias/${local.name}-bundle-signing"
  target_key_id = aws_kms_key.bundle_signing.key_id
}
