variable "project" {
  description = "자원 이름 앞에 붙는 말"
  type        = string
  default     = "venfit"
}

variable "region" {
  type    = string
  default = "ap-northeast-2"
}

variable "aws_profile" {
  description = "로컬 apply용 AWS 프로필 이름. CI에서는 빈 값"
  type        = string
  default     = ""
}

# ---------- 네트워크 ----------
variable "vpc_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "azs" {
  description = "RDS 서브넷 그룹이 AZ 2개를 요구해서 2개를 둔다(DB 자체는 단일 AZ)"
  type        = list(string)
  default     = ["ap-northeast-2a", "ap-northeast-2c"]
}

# ---------- DB ----------
variable "enable_central_db" {
  description = "중앙 RDS를 만들지. v1.9 그림에는 중앙 DB가 없다(Fargate + DuckDB, 결과는 S3). 데이터 담당 확인 후 기본값을 정한다"
  type        = bool
  default     = true
}

variable "db_instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "db_allocated_storage" {
  type    = number
  default = 20
}

variable "db_engine_version" {
  description = "세부 버전까지 적는다. 노트북 환경(venfit-central compose.yaml), 고객사 Aurora와 같은 값"
  type        = string
  default     = "16.16"
}

variable "db_deletion_protection" {
  description = "시연 기간이 끝나면 false로 바꾸고 지운다"
  type        = bool
  default     = true
}

variable "db_skip_final_snapshot" {
  description = "지울 때 최종 스냅샷을 남기지 않는다. 같은 날 만들고 지우는 사전 점검에서만 true(스냅샷 이름이 고정이라 남으면 다시 만들 때 충돌하고 저장 비용이 남는다)"
  type        = bool
  default     = false
}

# ---------- 지우기(사전 점검) ----------
variable "secret_recovery_window_days" {
  description = "비밀 값을 지운 뒤 복구 대기 일수. 0이면 바로 지워져 같은 이름으로 곧바로 다시 만들 수 있다(사전 점검). 본 배포는 30"
  type        = number
  default     = 30

  validation {
    condition     = var.secret_recovery_window_days == 0 || (var.secret_recovery_window_days >= 7 && var.secret_recovery_window_days <= 30)
    error_message = "0 또는 7~30."
  }
}

variable "force_destroy_data" {
  description = "지울 때 S3 버킷 안 객체와 ECR 이미지까지 함께 지운다. 사전 점검에서만 true"
  type        = bool
  default     = false
}

# ---------- 수집 배치 ----------
variable "signal_min_customers" {
  description = "신호를 supply_summary로 배포할 때 필요한, 현재 동의한 서로 다른 고객사 수. 이 수 이상이면 사람의 공개 승인 없이 배포하고, 적어지면 다음 변경분에서 지운다. 배치 환경 변수 SIGNAL_MIN_CUSTOMERS로 넘긴다. 실제 배포 기준은 중앙 DB 뷰가 3으로 정한다. 이 값만 바꿔서는 배포 기준이 바뀌지 않는다"
  type        = number
  default     = 3

  validation {
    condition     = var.signal_min_customers >= 2
    error_message = "한 고객사의 신호만으로 승격되지 않게 2 이상으로 둔다."
  }
}

variable "collector_image_tag" {
  description = "CENTRAL 앱 CI가 ECR에 올린 이미지 태그"
  type        = string
  default     = "bootstrap"
}

variable "collector_cpu" {
  type    = number
  default = 1024
}

variable "collector_memory" {
  type    = number
  default = 2048
}

variable "collector_schedule" {
  description = "EventBridge Scheduler 식(서울 시간). 기본: 매일 03:00"
  type        = string
  default     = "cron(0 3 * * ? *)"
}

variable "spec_model_id" {
  description = "스펙 분해에 쓰는 Bedrock 모델 ID(작업 지시 v9 PR D). Global 추론 프로필 global.<ID>로만 부른다. 서울은 Claude Haiku 5.5를 global로만 제공"
  type        = string
  default     = "anthropic.claude-haiku-5-5"
}

variable "schema_model_id" {
  description = "스키마 생성(스펙 종류마다 한 번)에 쓰는 Bedrock 모델 ID. 스펙 분해와 같은 Haiku 5.5(팀 결정 2026-12-23). Global 추론 프로필 global.<ID>로만 부른다"
  type        = string
  default     = "anthropic.claude-haiku-5-5"
}

variable "fallback_model_id" {
  description = "Haiku 5.5가 장애일 때 배치가 쓰는 대체 LLM(팀 결정 2026-12-23, 고객사와 같음). Global 추론 프로필 global.<ID>로만 부른다. OpenAI API가 아니라 Bedrock이다"
  type        = string
  default     = "openai.gpt-6-luna"
}

variable "embedding_model_id" {
  description = "정의(카테고리·스펙·값)를 벡터로 바꾸는 Bedrock 모델 ID. 서울 리전 안에서 바로 부른다(global 프로필 없음). 고객사(venfit-infra-customer bedrock_embedding_model_id)와 같아야 한다"
  type        = string
  default     = "amazon.titan-embed-text-v2:0"
}

variable "embedding_dimensions" {
  description = "벡터 차원. 고객사와 ERD도 1024다. 바꾸면 벡터를 모두 다시 만들어야 한다"
  type        = number
  default     = 1024
  validation {
    condition     = contains([256, 512, 1024], var.embedding_dimensions)
    error_message = "Titan Text Embeddings V2는 256, 512, 1024만 된다."
  }
}

variable "spec_llm_daily_call_limit" {
  description = "배치가 하루에 부를 수 있는 Bedrock 호출 상한(스펙 분해, 스키마 생성, 대체 모델, 정의 임베딩 합계. 환경 변수 SPEC_LLM_DAILY_CALL_LIMIT, 앱이 지킨다). 서로 다른 스펙 값만 한 번씩 분해하므로 첫날 뒤에는 새 값만 부른다. 500회 × 약 1천 토큰이면 하루 0.1 USD 안팎(Haiku 5.5)"
  type        = number
  default     = 500
  validation {
    condition     = var.spec_llm_daily_call_limit >= 0
    error_message = "0 이상. 0이면 LLM을 부르지 않는다."
  }
}

variable "collector_schedule_enabled" {
  description = "매일 배치와 Neo4j 시작 스케줄을 켤지. venfit-central의 daily 명령이 아직 구현 전이라 꺼 둔다(켜면 매일 실패한다). 구현되면 true로 바꾼다"
  type        = bool
  default     = false
}

# ---------- 중앙 Neo4j ----------
variable "enable_central_neo4j" {
  description = "중앙 Neo4j EC2(그래프 원본)를 만들지. 중앙 RDS가 정본이라 지워도 다시 채울 수 있다"
  type        = bool
  default     = true
}

variable "neo4j_instance_type" {
  description = "arm64여야 한다(AMI가 arm64)"
  type        = string
  default     = "t4g.medium"
}

variable "neo4j_start_schedule" {
  description = "Neo4j를 켜는 시각(서울 시간). 배치(collector_schedule) 30분 전으로 맞춘다"
  type        = string
  default     = "cron(30 2 * * ? *)"
}

variable "neo4j_stop_schedule" {
  description = "Neo4j를 끄는 시각(서울 시간). 배치가 더 오래 걸리면 늦춘다. 1시간에 약 0.04 USD"
  type        = string
  default     = "cron(30 5 * * ? *)"
}

# ---------- 비용 ----------
variable "budget_limit_usd" {
  description = "월 예산(USD). 환경마다 envs/<환경>.tfvars에서 정한다: 운영(prod) 30, 사전 점검(precheck) 20"
  type        = number
  default     = 30
}

variable "budget_alert_thresholds" {
  description = "실제 금액이 예산의 몇 %를 넘으면 메일을 보낼지. 예측 100% 알림은 따로 하나 더 있다(예산 하나에 알림 5개까지)"
  type        = list(number)
  default     = [50, 80, 100]

  validation {
    condition     = length(var.budget_alert_thresholds) <= 4 && alltrue([for t in var.budget_alert_thresholds : t > 0])
    error_message = "알림 비율은 4개 이하, 0보다 커야 한다(예측 100% 알림을 합쳐 5개 한도)."
  }
}

variable "budget_emails" {
  description = "예산 경보를 받을 메일(공개 로그에 나오지 않게 sensitive)"
  type        = list(string)
  default     = []
  sensitive   = true
}

variable "log_retention_days" {
  type    = number
  default = 30
}
