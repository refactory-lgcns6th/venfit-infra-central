# 스펙 분해(작업 지시 v9 PR D): 수집 배치가 서로 다른 스펙 값만 한 번씩 LLM으로 분해한다.
#   모델은 Claude Haiku 5.5 Global 교차 리전 추론 프로필(global.<ID>) 하나로 한정한다. 서울은 global만 된다.
#   요청이 해외 리전에서 처리될 수 있다. 보내는 것은 공개 스펙 값(규격 문자열)뿐이고 고객사 거래 정보는 없다.
#   하루 호출 상한은 배치 환경 변수 SPEC_LLM_DAILY_CALL_LIMIT(앱이 지킨다). 예산 알림(월 30 USD)은 그대로.
# IAM은 AWS 문서의 Global cross-Region inference 예시(3단계)를 따른다.
#   1) 이 리전의 global 추론 프로필
#   2) 이 리전의 기반 모델(그 프로필을 거칠 때만)
#   3) 리전 없는 기반 모델 ARN(그 프로필을 거칠 때만, RequestedRegion = unspecified)
# 출처: https://docs.aws.amazon.com/bedrock/latest/userguide/global-cross-region-inference.html
# 모델 사용 신청은 계정마다 따로다. 중앙 운영 계정에서도 apply 전에 Claude Haiku 5.5 사용 신청을 한다(사람).
locals {
  spec_bedrock_actions = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
  spec_global_profile  = "arn:aws:bedrock:${var.region}:${local.account_id}:inference-profile/global.${var.spec_model_id}"
}

data "aws_iam_policy_document" "collector_bedrock" {
  statement {
    sid       = "GlobalInferenceProfile"
    actions   = local.spec_bedrock_actions
    resources = [local.spec_global_profile]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }

  statement {
    sid       = "InRegionModelViaGlobalProfile"
    actions   = local.spec_bedrock_actions
    resources = ["arn:aws:bedrock:${var.region}::foundation-model/${var.spec_model_id}"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
    condition {
      test     = "StringEquals"
      variable = "bedrock:InferenceProfileArn"
      values   = [local.spec_global_profile]
    }
  }

  statement {
    sid       = "GlobalModelViaProfile"
    actions   = local.spec_bedrock_actions
    resources = ["arn:aws:bedrock:::foundation-model/${var.spec_model_id}"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = ["unspecified"]
    }
    condition {
      test     = "StringEquals"
      variable = "bedrock:InferenceProfileArn"
      values   = [local.spec_global_profile]
    }
  }
}

resource "aws_iam_role_policy" "collector_bedrock" {
  name   = "spec-decompose-bedrock"
  role   = aws_iam_role.collector_task.id
  policy = data.aws_iam_policy_document.collector_bedrock.json
}
