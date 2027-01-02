# 앱 레포(venfit-central) 배포 역할. venfit-central의 GitHub Actions가 main에서만 쓴다.
# 할 수 있는 것은 두 가지뿐이다.
#   1) 배포 API 함수 코드 갱신 (설정·권한·URL은 못 바꾼다)
#   2) 수집 배치 이미지를 ECR에 올리기 (지우기는 못 한다)
# 새 이미지를 배치에 쓰는 것은 collector_image_tag를 바꾸는 이 레포의 PR로 한다. 그래서 ECS·iam:PassRole은 주지 않는다.
# 함수와 저장소는 본체(api.tf, ecr.tf)가 만들고 state가 달라 이름으로 가리킨다. 본체에서 이름을 바꾸면 여기도 바꾼다.
variable "app_github_subject_prefix" {
  description = "앱 배포 역할이 믿는 레포(venfit-central)의 OIDC sub 앞부분"
  type        = string
  default     = "repo:refactory-lgcns6th@356102277/venfit-central@1482280142"

  validation {
    condition     = can(regex("^repo:[^/:*?]+/[^/:*?]+$", var.app_github_subject_prefix))
    error_message = "repo:소유자/레포 형식이어야 한다. 와일드카드(*, ?)는 쓸 수 없다."
  }
}

# main 브랜치에서 돈 작업만. PR과 다른 브랜치는 못 쓴다.
# 작업에 environment를 적으면 sub가 environment 형식으로 바뀌어 거부된다.
data "aws_iam_policy_document" "app_deploy_trust" {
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
      values   = ["${var.app_github_subject_prefix}:ref:refs/heads/main"]
    }
  }
}

data "aws_iam_policy_document" "app_deploy" {
  count = var.create_github_roles ? 1 : 0

  # GetFunction*은 갱신이 끝났는지 확인할 때 쓴다
  statement {
    sid = "UpdateDistributionApiCode"
    actions = [
      "lambda:UpdateFunctionCode",
      "lambda:GetFunction",
      "lambda:GetFunctionConfiguration",
    ]
    resources = ["arn:aws:lambda:${var.region}:${data.aws_caller_identity.current.account_id}:function:${var.name}-distribution-api"]
  }

  # 로그인 토큰은 저장소 단위로 좁힐 수 없다
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PushCollectorImage"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = ["arn:aws:ecr:${var.region}:${data.aws_caller_identity.current.account_id}:repository/${var.name}/collector"]
  }
}

resource "aws_iam_role" "app_deploy" {
  count = var.create_github_roles ? 1 : 0

  name                 = "${var.name}-github-app-deploy"
  assume_role_policy   = data.aws_iam_policy_document.app_deploy_trust[0].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "app_deploy" {
  count = var.create_github_roles ? 1 : 0

  name   = "app-deploy"
  role   = aws_iam_role.app_deploy[0].id
  policy = data.aws_iam_policy_document.app_deploy[0].json
}

output "app_deploy_role_arn" {
  description = "venfit-central 레포 Secret AWS_DEPLOY_ROLE_ARN 에 넣는다"
  value       = one(aws_iam_role.app_deploy[*].arn)
}
