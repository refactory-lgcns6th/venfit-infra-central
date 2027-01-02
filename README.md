# venfit-infra-central-v2

벤핏 중앙 서버 인프라(Terraform). 기존 [venfit-infra-central](https://github.com/refactory-lgcns6th/venfit-infra-central)의 내용을 PR로 나눠 검토받고 승인받으며 옮기는 레포.

- 작업 규칙: [AGENTS.md](AGENTS.md)
- 이관이 끝날 때까지 실제 기준은 기존 레포임

## 기준 레포를 바꿀 때 챙길 것

- PR의 plan 댓글과 수동 apply(기존 `terraform.yml`의 `plan`·`apply` 작업): AWS에 접속하므로 처음 구성에서 뺌. PR로 검토받고 옮김
- Secret `AWS_PLAN_ROLE_ARN`·`TF_STATE_BUCKET`, Variable `AWS_CONNECTED`·`AWS_REGION`, Environment `central`
- AWS 역할이 믿는 레포 주소(`bootstrap`의 `github_subject_prefix`): 기존 레포로 고정돼 있음
