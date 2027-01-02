output "db_endpoint" {
  description = "enable_central_db = false 이면 null"
  value       = one(aws_db_instance.central[*].address)
}

output "db_master_secret_arn" {
  description = "RDS가 만든 마스터 계정 비밀 값 위치"
  value       = one([for db in aws_db_instance.central : db.master_user_secret[0].secret_arn])
}

output "raw_bucket" {
  value = aws_s3_bucket.this["raw"].bucket
}

output "bundle_bucket" {
  value = aws_s3_bucket.this["bundle"].bucket
}

output "collector_ecr_url" {
  description = "CENTRAL 앱 CI가 이미지를 올릴 곳"
  value       = aws_ecr_repository.collector.repository_url
}

output "collector_run_network" {
  description = "aws ecs run-task로 손으로 돌릴 때 쓰는 네트워크 값"
  value = {
    subnets         = module.vpc.public_subnets
    security_groups = [aws_security_group.collector.id]
  }
}
