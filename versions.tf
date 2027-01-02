terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.28"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.6"
    }
  }
}

provider "aws" {
  region = var.region

  # 로컬에서 apply할 때만 프로필을 쓴다. CI(OIDC)에서는 비워 둔다.
  profile = var.aws_profile != "" ? var.aws_profile : null

  default_tags {
    tags = {
      Project   = var.project
      Owner     = "venfit-central"
      ManagedBy = "terraform"
      Repo      = "refactory-lgcns6th/venfit-infra-central"
    }
  }
}

data "aws_caller_identity" "current" {}

locals {
  name       = "${var.project}-central"
  account_id = data.aws_caller_identity.current.account_id
}
