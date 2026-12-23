# 수집 배치 이미지(collector, glossary, bundle, migrate 명령을 한 이미지에)
# venfit-central CI가 올린다(역할: bootstrap/app_deploy.tf. 저장소 이름을 바꾸면 거기도 바꾼다)
resource "aws_ecr_repository" "collector" {
  name                 = "${local.name}/collector"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = var.force_destroy_data # 사전 점검에서만 true: 이미지가 있어도 지운다

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "collector" {
  repository = aws_ecr_repository.collector.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "최근 이미지 10개만 남김"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 10
      }
      action = { type = "expire" }
    }]
  })
}
