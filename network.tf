# 중앙 VPC
# - 퍼블릭 서브넷: 수집 배치(Fargate, 공인 IP로 바로 밖에 나감)
# - DB 서브넷: RDS
# - 프라이빗 서브넷 1개: 중앙 Neo4j(neo4j.tf). 공인 IP 없이 IPv6 나가기 전용 게이트웨이로만 나간다(들어오는 길 없음, 시간 요금 없음)
# - NAT 없음(비용). 배포 API Lambda는 VPC 밖에 둔다.
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.16"

  name = local.name
  cidr = var.vpc_cidr
  azs  = var.azs

  public_subnets   = [for i, _ in var.azs : cidrsubnet(var.vpc_cidr, 8, i)]
  database_subnets = [for i, _ in var.azs : cidrsubnet(var.vpc_cidr, 8, i + 10)]

  private_subnets = [cidrsubnet(var.vpc_cidr, 8, 20)]

  # IPv6는 프라이빗 서브넷에만 준다(퍼블릭·DB 서브넷은 IPv4 그대로)
  enable_ipv6                                    = true
  create_egress_only_igw                         = true
  private_subnet_ipv6_prefixes                   = [20]
  private_subnet_assign_ipv6_address_on_creation = true
  # 모듈은 enable_ipv6면 모든 서브넷에 아래 둘을 켠다(기본값 true). IPv6 주소가 없는 서브넷에서는 AWS가 거부한다(12/22 사전 점검)
  public_subnet_enable_dns64                                     = false
  public_subnet_enable_resource_name_dns_aaaa_record_on_launch   = false
  database_subnet_enable_dns64                                   = false
  database_subnet_enable_resource_name_dns_aaaa_record_on_launch = false

  create_database_subnet_group       = true
  create_database_subnet_route_table = true

  enable_nat_gateway   = false
  enable_dns_hostnames = true
  enable_dns_support   = true
}

resource "aws_security_group" "collector" {
  name        = "${local.name}-collector"
  description = "Collector batch (Fargate): outbound only"
  vpc_id      = module.vpc.vpc_id

  egress {
    description = "HTTPS to public APIs, homepages, AWS APIs"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "db" {
  count = var.enable_central_db ? 1 : 0

  name        = "${local.name}-db"
  description = "Central PostgreSQL: only from collector batch"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description     = "PostgreSQL from collector"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.collector.id]
  }
}
