# 중앙 업체 DB (메타데이터 DB v3: vendor + 메타데이터·용어집 13개 표)
# enable_central_db = false 이면 만들지 않는다(v1.9: Fargate + DuckDB, 결과는 S3).
# 테이블은 CENTRAL 앱 레포의 migrations/가 만든다. 여기서는 DB 인스턴스만.
# 마스터 비밀번호는 RDS가 Secrets Manager에 만들고 돌린다(코드·state에 안 남음).
resource "aws_db_instance" "central" {
  count = var.enable_central_db ? 1 : 0

  identifier = "${local.name}-db"

  engine         = "postgres"
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  allocated_storage     = var.db_allocated_storage
  max_allocated_storage = var.db_allocated_storage * 5
  storage_type          = "gp3"
  storage_encrypted     = true

  db_name                     = "venfit"
  username                    = "venfit_admin"
  manage_master_user_password = true

  db_subnet_group_name   = module.vpc.database_subnet_group_name
  vpc_security_group_ids = [aws_security_group.db[0].id]
  publicly_accessible    = false
  multi_az               = false

  backup_retention_period = 7
  backup_window           = "17:00-18:00" # UTC = 서울 02:00-03:00, 수집 배치 직전
  maintenance_window      = "sun:18:30-sun:19:30"

  deletion_protection       = var.db_deletion_protection
  skip_final_snapshot       = var.db_skip_final_snapshot
  final_snapshot_identifier = var.db_skip_final_snapshot ? null : "${local.name}-db-final"
  copy_tags_to_snapshot     = true

  auto_minor_version_upgrade   = false # 버전은 db_engine_version으로만 바꾼다
  performance_insights_enabled = false
}

# count를 붙이면서 주소가 바뀌었다. 이미 만든 DB가 있어도 지우고 다시 만들지 않게 한다.
moved {
  from = aws_db_instance.central
  to   = aws_db_instance.central[0]
}

moved {
  from = aws_security_group.db
  to   = aws_security_group.db[0]
}
