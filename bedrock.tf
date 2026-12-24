# 수집 배치의 LLM 호출(작업 지시 v9 PR D, v10 PR F)
#   spec   : 스펙 분해. 서로 다른 스펙 값만 한 번씩. Claude Haiku 5.5(기본)
#   schema : 스펙 종류마다 한 번 스키마를 만들 때만. 역시 Haiku 5.5(팀 결정 2026-12-23)
#   fallback : Haiku 5.5가 장애일 때만. GPT-6 Luna(고객사와 같음). OpenAI API가 아니라 Bedrock으로 부른다
#              출처: https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-openai-gpt-6-luna.html
#   embedding : 정의(카테고리·스펙·값)를 벡터로. Titan Text Embeddings V2, 1024차원. 고객사와 같은 모델·차원이어야 한다.
#               global 프로필이 없고 서울 리전 안에서만 부른다.
#               출처: https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-amazon-titan-text-embeddings-v2.html
#   LLM은 모델마다 Global 교차 리전 추론 프로필(global.<ID>)로만 부른다. 서울은 global만 된다.
#   요청이 해외 리전에서 처리될 수 있다. LLM에 보내는 것은 공개 스펙 값(규격 문자열)뿐이다. 고객사 품목명은 보내지 않는다.
#   임베딩(Titan, 서울 리전)에는 고객사가 동의한 입고 품목명도 보낸다.
#   하루 호출 상한은 배치 환경 변수 SPEC_LLM_DAILY_CALL_LIMIT(임베딩까지 합계, 앱이 지킨다). 예산 알림(월 30 USD)은 그대로.
# IAM은 AWS 문서의 Global cross-Region inference 예시(3단계)를 따른다. LLM 모델마다 세 문장이다.
#   1) 이 리전의 global 추론 프로필
#   2) 이 리전의 기반 모델(자기 프로필을 거칠 때만)
#   3) 리전 없는 기반 모델 ARN(자기 프로필을 거칠 때만, RequestedRegion = unspecified)
# 출처: https://docs.aws.amazon.com/bedrock/latest/userguide/global-cross-region-inference.html
# 모델 사용 신청은 계정마다 따로다. 중앙 운영 계정에서도 apply 전에 Haiku 5.5의 사용 신청을 한다(사람).
locals {
  batch_bedrock_actions = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
  # 두 단계가 같은 모델이면 문장을 한 벌만 만든다
  batch_models = merge(
    { Spec = var.spec_model_id, Fallback = var.fallback_model_id },
    var.schema_model_id == var.spec_model_id ? {} : { Schema = var.schema_model_id },
  )
  batch_model_profiles = {
    for k, id in local.batch_models : k => "arn:aws:bedrock:${var.region}:${local.account_id}:inference-profile/global.${id}"
  }
}

data "aws_iam_policy_document" "collector_bedrock" {
  dynamic "statement" {
    for_each = local.batch_models
    content {
      sid       = "${statement.key}GlobalInferenceProfile"
      actions   = local.batch_bedrock_actions
      resources = [local.batch_model_profiles[statement.key]]
      condition {
        test     = "StringEquals"
        variable = "aws:RequestedRegion"
        values   = [var.region]
      }
    }
  }

  dynamic "statement" {
    for_each = local.batch_models
    content {
      sid       = "${statement.key}InRegionModelViaProfile"
      actions   = local.batch_bedrock_actions
      resources = ["arn:aws:bedrock:${var.region}::foundation-model/${statement.value}"]
      condition {
        test     = "StringEquals"
        variable = "aws:RequestedRegion"
        values   = [var.region]
      }
      condition {
        test     = "StringEquals"
        variable = "bedrock:InferenceProfileArn"
        values   = [local.batch_model_profiles[statement.key]]
      }
    }
  }

  dynamic "statement" {
    for_each = local.batch_models
    content {
      sid       = "${statement.key}GlobalModelViaProfile"
      actions   = local.batch_bedrock_actions
      resources = ["arn:aws:bedrock:::foundation-model/${statement.value}"]
      condition {
        test     = "StringEquals"
        variable = "aws:RequestedRegion"
        values   = ["unspecified"]
      }
      condition {
        test     = "StringEquals"
        variable = "bedrock:InferenceProfileArn"
        values   = [local.batch_model_profiles[statement.key]]
      }
    }
  }

  # OpenAI 모델(GPT-6 Luna)은 추론 프로필과 함께 계정의 기본 프로젝트에도 InvokeModel 권한이 필요하다(모델 카드)
  statement {
    sid       = "DefaultProject"
    actions   = local.batch_bedrock_actions
    resources = ["arn:aws:bedrock:${var.region}:${local.account_id}:project/default"]
  }

  statement {
    sid       = "EmbeddingInRegionModel"
    actions   = ["bedrock:InvokeModel"]
    resources = ["arn:aws:bedrock:${var.region}::foundation-model/${var.embedding_model_id}"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }
}

resource "aws_iam_role_policy" "collector_bedrock" {
  name   = "batch-bedrock"
  role   = aws_iam_role.collector_task.id
  policy = data.aws_iam_policy_document.collector_bedrock.json
}
