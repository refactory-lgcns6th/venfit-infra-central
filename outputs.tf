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

output "ecs_cluster" {
  value = aws_ecs_cluster.this.name
}

output "collector_task_definition" {
  value = aws_ecs_task_definition.collector.family
}

output "collector_run_network" {
  description = "aws ecs run-task로 손으로 돌릴 때 쓰는 네트워크 값"
  value = {
    subnets         = module.vpc.public_subnets
    security_groups = [aws_security_group.collector.id]
  }
}

output "distribution_api_url" {
  description = "고객사 미러링 작업이 부를 주소"
  value       = aws_lambda_function_url.distribution_api.function_url
}

output "bundle_signing_key_arn" {
  description = "묶음 서명 KMS 키. 공개키는 aws kms get-public-key 로 받는다"
  value       = aws_kms_key.bundle_signing.arn
}

output "bundle_signing_key_alias" {
  value = aws_kms_alias.bundle_signing.name
}

output "neo4j_instance_id" {
  description = "중앙 Neo4j EC2. 접속: aws ssm start-session --target <ID>. enable_central_neo4j = false 이면 null"
  value       = one(aws_instance.neo4j[*].id)
}

output "neo4j_uri" {
  description = "수집 배치가 쓰는 주소(사설 IP, 켜고 꺼도 바뀌지 않는다)"
  value       = one([for i in aws_instance.neo4j : "bolt://${i.private_ip}:7687"])
}

output "neo4j_auth_secret_arn" {
  description = "중앙 Neo4j 계정 비밀 값 위치"
  value       = aws_secretsmanager_secret.neo4j_auth.arn
}
