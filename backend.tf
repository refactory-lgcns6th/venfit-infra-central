# state는 bootstrap/에서 만든 S3 버킷에 둔다. 값은 backend.hcl로 넘긴다.
#   terraform init -backend-config=backend.hcl
# 계정을 만들기 전에는 terraform init -backend=false 로 문법만 확인한다.
terraform {
  backend "s3" {}
}
