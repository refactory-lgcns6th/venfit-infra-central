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
