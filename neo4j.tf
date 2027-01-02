# 중앙 Neo4j(작업 지시 v10): 부품 스펙 그래프의 원본. EC2 1대를 배치 시간에만 켠다.
#   정본은 중앙 RDS다. 배치가 LLM 결과를 RDS에 저장한 뒤 RDS를 읽어 여기에 쓴다. 이 서버는 RDS만으로 다시 만들 수 있다.
#   고객사로는 연결하지 않는다. 변경분은 배치가, 기준 덤프는 첫 설치 때 사람이 이 서버에서 묶음(bundle 버킷 graph/)에 넣고, 고객사가 배포 API로 받아 간다.
#
# 네트워크: 비공개 서브넷, 공인 IP 없음. NAT와 인터페이스 엔드포인트도 두지 않는다(월 30 USD 예산).
#   밖으로 나가는 길은 IPv6 나가기 전용 게이트웨이(egress-only internet gateway, 시간 요금 없음) 하나다. 밖에서 들어올 수 없다.
#   그래서 이 서버가 부르는 곳은 모두 IPv6 주소가 있어야 한다(2026-12-22 DNS로 확인):
#     SSM(ssm·ssmmessages.<리전>.api.aws, 에이전트 UseDualStackEndpoint), Secrets Manager, AL2023 저장소, Docker Hub
#
# 켜는 시간: 02:30 시작(배치 03:00의 30분 전), 05:30 중지. 하루 3시간.
locals {
  # venfit-deploy versions.env와 같은 값. 덤프는 만든 쪽과 읽는 쪽 버전이 같아야 하므로 세 곳(고객사·중앙·로컬)을 함께 올린다.
  # 출처: https://hub.docker.com/_/neo4j (5의 장기 지원판, linux/amd64·arm64 다중 아키텍처 digest)
  neo4j_image = "neo4j:5.26.35-community@sha256:1d8d184679210c332c1ce719bc6b4d17dbed03ee80c419d0c10296fe6ecf3fd5"
  neo4j_count = var.enable_central_neo4j ? 1 : 0
  neo4j_tags  = { Component = "neo4j-central" }

  neo4j_schedules = var.enable_central_neo4j ? {
    start = { expression = var.neo4j_start_schedule, action = "startInstances" }
    stop  = { expression = var.neo4j_stop_schedule, action = "stopInstances" }
  } : {}
}

# ---------- 비밀 값 ----------
# 비밀번호는 Terraform이 만들어 state에도 남는다(state 버킷은 암호화·비공개). 출력하지 않는다.
resource "random_password" "neo4j" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "neo4j_auth" { # nosemgrep: aws-secretsmanager-secret-unencrypted
  name                    = "${local.name}/neo4j-auth"
  description             = "중앙 Neo4j 계정(JSON: username, password)"
  recovery_window_in_days = var.secret_recovery_window_days
  tags                    = local.neo4j_tags
}

resource "aws_secretsmanager_secret_version" "neo4j_auth" {
  secret_id = aws_secretsmanager_secret.neo4j_auth.id
  secret_string = jsonencode({
    username = "neo4j"
    password = random_password.neo4j.result
  })
}

# ---------- 보안 그룹 ----------
resource "aws_security_group" "neo4j" {
  count       = local.neo4j_count
  name        = "${local.name}-neo4j"
  description = "Central Neo4j: bolt only from collector batch"
  vpc_id      = module.vpc.vpc_id
  tags        = local.neo4j_tags

  ingress {
    description     = "bolt from collector"
    from_port       = 7687
    to_port         = 7687
    protocol        = "tcp"
    security_groups = [aws_security_group.collector.id]
  }

  egress {
    description      = "HTTPS over IPv6: SSM, Secrets Manager, AL2023 repo, Docker Hub"
    from_port        = 443
    to_port          = 443
    protocol         = "tcp"
    ipv6_cidr_blocks = ["::/0"]
  }
}

# ---------- 역할: SSM 접속 + 자기 비밀 값 읽기 + 기준 덤프 올리기 ----------
data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "neo4j" {
  count              = local.neo4j_count
  name               = "${local.name}-neo4j"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "neo4j_ssm" {
  count      = local.neo4j_count
  role       = aws_iam_role.neo4j[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "neo4j" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.neo4j_auth.arn]
  }
}

resource "aws_iam_role_policy" "neo4j" {
  count  = local.neo4j_count
  name   = "read-neo4j-auth"
  role   = aws_iam_role.neo4j[0].id
  policy = data.aws_iam_policy_document.neo4j.json
}

# 고객사 첫 설치 때 이 서버에서 뜬 기준 덤프만 올린다(README "기준 덤프"). 읽기·지우기·다른 파일 쓰기는 주지 않는다
data "aws_iam_policy_document" "neo4j_dump" {
  statement {
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.this["bundle"].arn}/graph/base-v*.dump"]
  }
}

resource "aws_iam_role_policy" "neo4j_dump" {
  count  = local.neo4j_count
  name   = "upload-base-dump"
  role   = aws_iam_role.neo4j[0].id
  policy = data.aws_iam_policy_document.neo4j_dump.json
}

resource "aws_iam_instance_profile" "neo4j" {
  count = local.neo4j_count
  name  = "${local.name}-neo4j"
  role  = aws_iam_role.neo4j[0].name
}

# ---------- EC2 ----------
data "aws_ssm_parameter" "al2023_arm64" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

resource "aws_instance" "neo4j" {
  count                  = local.neo4j_count
  ami                    = data.aws_ssm_parameter.al2023_arm64.insecure_value
  instance_type          = var.neo4j_instance_type
  subnet_id              = module.vpc.private_subnets[0]
  vpc_security_group_ids = [aws_security_group.neo4j[0].id]
  iam_instance_profile   = aws_iam_instance_profile.neo4j[0].name

  # 공인 IPv4 없음. IPv6 주소는 나가기 전용 게이트웨이로만 쓰인다
  associate_public_ip_address = false
  ipv6_address_count          = 1

  user_data = templatefile("${path.module}/templates/neo4j-user-data.sh.tftpl", {
    region    = var.region
    secret_id = aws_secretsmanager_secret.neo4j_auth.name
    image     = local.neo4j_image
  })

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1 # 컨테이너는 역할을 쓰지 않는다
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 30
    encrypted   = true
    tags        = merge(local.neo4j_tags, { Name = "${local.name}-neo4j", Snapshot = "${local.name}-neo4j-weekly" })
  }

  tags = merge(local.neo4j_tags, { Name = "${local.name}-neo4j" })

  lifecycle {
    # 새 AMI가 나올 때마다, 또는 시작 스크립트를 고칠 때마다 서버가 바뀌지 않게 한다. 바꿀 때는 -replace로 한다(RDS에서 다시 채운다)
    ignore_changes = [ami, user_data]
  }

  depends_on = [
    aws_secretsmanager_secret_version.neo4j_auth,
    aws_iam_role_policy.neo4j,
    aws_iam_role_policy_attachment.neo4j_ssm,
    module.vpc,
  ]
}

# ---------- 켜고 끄기 ----------
resource "aws_iam_role" "neo4j_scheduler" {
  count              = local.neo4j_count
  name               = "${local.name}-neo4j-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

data "aws_iam_policy_document" "neo4j_scheduler" {
  count = local.neo4j_count
  statement {
    actions   = ["ec2:StartInstances", "ec2:StopInstances"]
    resources = [aws_instance.neo4j[0].arn]
  }
}

resource "aws_iam_role_policy" "neo4j_scheduler" {
  count  = local.neo4j_count
  name   = "start-stop-neo4j"
  role   = aws_iam_role.neo4j_scheduler[0].id
  policy = data.aws_iam_policy_document.neo4j_scheduler[0].json
}

resource "aws_scheduler_schedule" "neo4j" {
  for_each                     = local.neo4j_schedules
  name                         = "${local.name}-neo4j-${each.key}"
  schedule_expression          = each.value.expression
  schedule_expression_timezone = "Asia/Seoul"
  # 끄는 쪽은 배치 스케줄을 꺼도 살려 둔다. 손으로 켠 채 잊어도 다음 새벽에 꺼진다
  state = each.key == "stop" || var.collector_schedule_enabled ? "ENABLED" : "DISABLED"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:ec2:${each.value.action}"
    role_arn = aws_iam_role.neo4j_scheduler[0].arn
    input    = jsonencode({ InstanceIds = [aws_instance.neo4j[0].id] })

    retry_policy {
      maximum_retry_attempts = 3
    }
  }
}

# ---------- 백업: 주 1회 스냅샷, 2개 보관 ----------
data "aws_iam_policy_document" "dlm_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "neo4j_snapshot" {
  count              = local.neo4j_count
  name               = "${local.name}-neo4j-snapshot"
  assume_role_policy = data.aws_iam_policy_document.dlm_assume.json
}

resource "aws_iam_role_policy_attachment" "neo4j_snapshot" {
  count      = local.neo4j_count
  role       = aws_iam_role.neo4j_snapshot[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "neo4j" {
  count              = local.neo4j_count
  description        = "Weekly snapshot of central Neo4j volume - keep 2"
  execution_role_arn = aws_iam_role.neo4j_snapshot[0].arn
  state              = "ENABLED"
  tags               = local.neo4j_tags

  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = { Snapshot = "${local.name}-neo4j-weekly" }

    schedule {
      name = "weekly"
      create_rule {
        cron_expression = "cron(0 21 ? * SAT *)" # UTC. 일요일 06:00 KST, 서버가 꺼진 뒤라 파일이 바뀌지 않는다
      }
      retain_rule {
        count = 2
      }
      copy_tags = true
    }
  }
}
