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
