# 수집 배치: EventBridge Scheduler(매일) -> ECS Fargate 작업 1개
# 같은 작업 정의를 command만 바꿔 마이그레이션에도 쓴다:
#   aws ecs run-task ... --overrides '{"containerOverrides":[{"name":"collector","command":["migrate"]}]}'
resource "aws_ecs_cluster" "this" {
  name = local.name

  setting {
    name  = "containerInsights"
    value = "disabled"
  }
}

resource "aws_cloudwatch_log_group" "collector" { # nosemgrep: aws-cloudwatch-log-group-unencrypted
  name              = "/ecs/${local.name}/collector"
  retention_in_days = var.log_retention_days
}

# ---------- IAM ----------
data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "collector_execution" {
  name               = "${local.name}-collector-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy_attachment" "collector_execution" {
  role       = aws_iam_role.collector_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "collector_execution_secrets" {
  statement {
    actions = ["secretsmanager:GetSecretValue"]
    resources = concat(
      [aws_secretsmanager_secret.public_api_keys.arn, aws_secretsmanager_secret.neo4j_auth.arn],
      [for db in aws_db_instance.central : db.master_user_secret[0].secret_arn],
    )
  }
}

resource "aws_iam_role_policy" "collector_execution_secrets" {
  name   = "read-secrets"
  role   = aws_iam_role.collector_execution.id
  policy = data.aws_iam_policy_document.collector_execution_secrets.json
}

resource "aws_iam_role" "collector_task" {
  name               = "${local.name}-collector-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

data "aws_iam_policy_document" "collector_task" {
  statement {
    sid       = "ListBuckets"
    actions   = ["s3:ListBucket"]
    resources = [for b in aws_s3_bucket.this : b.arn]
  }
  # AbortMultipartUpload: 큰 묶음 파일을 나눠 올리다 실패하면 올린 조각을 바로 지운다
  statement {
    sid       = "ReadWriteObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload"]
    resources = [for b in aws_s3_bucket.this : "${b.arn}/*"]
  }
}

resource "aws_iam_role_policy" "collector_task" {
  name   = "collector"
  role   = aws_iam_role.collector_task.id
  policy = data.aws_iam_policy_document.collector_task.json
}

# ---------- 작업 정의 ----------
resource "aws_ecs_task_definition" "collector" {
  family                   = "${local.name}-collector"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.collector_cpu
  memory                   = var.collector_memory
  execution_role_arn       = aws_iam_role.collector_execution.arn
  task_role_arn            = aws_iam_role.collector_task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name      = "collector"
    image     = "${aws_ecr_repository.collector.repository_url}:${var.collector_image_tag}"
    essential = true
    command   = ["daily"]
    environment = concat(flatten([for db in aws_db_instance.central : [
      { name = "DB_HOST", value = db.address },
      { name = "DB_PORT", value = tostring(db.port) },
      { name = "DB_NAME", value = db.db_name },
      ]]),
      [
        { name = "RAW_BUCKET", value = aws_s3_bucket.this["raw"].bucket },
        { name = "BUNDLE_BUCKET", value = aws_s3_bucket.this["bundle"].bucket },
        { name = "SIGNING_KEY_ID", value = aws_kms_key.bundle_signing.arn },
        # 신호: bundle 버킷 signals/<customer_ref>/<받은 날>/<요청 ID>.json 을 읽어 같은 신호는 한 번만 세고, 현재 동의한 서로 다른 customer_ref 수가 이 값 이상일 때만 배포한다(README "배포 API 경로")
        { name = "SIGNALS_PREFIX", value = "signals/" },
        { name = "CONSENT_PREFIX", value = "consent/" },
        { name = "SIGNAL_MIN_CUSTOMERS", value = tostring(var.signal_min_customers) },
        # LLM(bedrock.tf): Global 추론 프로필 ID와 하루 호출 상한(임베딩까지 합계). SCHEMA_MODEL_ID는 스펙 종류마다 한 번, 스키마를 만들 때만
        { name = "SPEC_MODEL_ID", value = "global.${var.spec_model_id}" },
        { name = "SCHEMA_MODEL_ID", value = "global.${var.schema_model_id}" },
        # Haiku 5.5가 장애일 때만 쓰는 대체 모델
        { name = "FALLBACK_MODEL_ID", value = "global.${var.fallback_model_id}" },
        # 정의 임베딩: 서울 리전 안 모델 ID 그대로(global. 없음). 요청에 dimensions를 넣는다
        { name = "EMBEDDING_MODEL_ID", value = var.embedding_model_id },
        { name = "EMBEDDING_DIMENSIONS", value = tostring(var.embedding_dimensions) },
        { name = "SPEC_LLM_DAILY_CALL_LIMIT", value = tostring(var.spec_llm_daily_call_limit) },
        # 그래프 묶음(기준 덤프·변경분)과 스펙별 스키마 JSON. bundle 버킷에 두고 manifest.json 하나로 서명한다
        { name = "GRAPH_PREFIX", value = "graph/" },
        { name = "SCHEMA_PREFIX", value = "schema/" },
      ],
      # 중앙 Neo4j(neo4j.tf). 사설 IP는 켜고 꺼도 바뀌지 않는다. 배치 30분 전에 켜진다
      [for i in aws_instance.neo4j : { name = "NEO4J_URI", value = "bolt://${i.private_ip}:7687" }],
    )
    secrets = concat(
      [for db in aws_db_instance.central : { name = "DB_CREDENTIALS", valueFrom = db.master_user_secret[0].secret_arn }],
      [{ name = "PUBLIC_API_KEYS", valueFrom = aws_secretsmanager_secret.public_api_keys.arn }],
      [
        { name = "NEO4J_USER", valueFrom = "${aws_secretsmanager_secret.neo4j_auth.arn}:username::" },
        { name = "NEO4J_PASSWORD", valueFrom = "${aws_secretsmanager_secret.neo4j_auth.arn}:password::" },
      ],
    )
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.collector.name
        awslogs-region        = var.region
        awslogs-stream-prefix = "collector"
      }
    }
  }])
}

# ---------- 매일 실행 ----------
data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = "${local.name}-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

data "aws_iam_policy_document" "scheduler" {
  statement {
    actions   = ["ecs:RunTask"]
    resources = ["${aws_ecs_task_definition.collector.arn_without_revision}:*"]
  }
  statement {
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.collector_execution.arn, aws_iam_role.collector_task.arn]
  }
}

resource "aws_iam_role_policy" "scheduler" {
  name   = "run-collector"
  role   = aws_iam_role.scheduler.id
  policy = data.aws_iam_policy_document.scheduler.json
}

resource "aws_scheduler_schedule" "collector_daily" {
  name                         = "${local.name}-collector-daily"
  schedule_expression          = var.collector_schedule
  schedule_expression_timezone = "Asia/Seoul"
  state                        = var.collector_schedule_enabled ? "ENABLED" : "DISABLED"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_ecs_cluster.this.arn
    role_arn = aws_iam_role.scheduler.arn

    ecs_parameters {
      task_definition_arn = aws_ecs_task_definition.collector.arn
      launch_type         = "FARGATE"
      task_count          = 1

      network_configuration {
        subnets          = module.vpc.public_subnets
        security_groups  = [aws_security_group.collector.id]
        assign_public_ip = true
      }
    }

    retry_policy {
      maximum_retry_attempts = 1
    }
  }
}
