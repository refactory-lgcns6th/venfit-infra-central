# 중앙 사전 점검 (팀원 개인 계정, 12/20 실행 끝남)

venfit-infra-customer 사전 점검과 **같은 계정, 같은 IAM 사용자**로 한다. 고객사를 만들고 **다 지운 뒤** 중앙을 한다. 두 시스템은 동시에 뜨지 않는다(고객사 쪽 자세한 내용은 venfit-infra-customer `docs/precheck.md`).

12/22 예정이던 것을 **12/20(일)에 앞당겨 끝냈다**(고객사 09:41~11:04, 중앙 11:05~11:36, state 버킷 11:40). 아래 시각은 12/20 실측이다. 처음 verify에서 나온 문제(함수 URL 403, S3 서명 URL 400, Windows 경로)는 PR #35로 고쳤고, 고친 뒤에는 verify가 2분이 안 걸린다.

| 시각 | 어디서 | 명령 | 하는 일 |
|---|---|---|---|
| 09:41 | venfit-infra-customer | `make precheck-preflight` → `bootstrap` → `apply` → `verify` → `permissions` → `destroy` → `leftovers` | 고객사 만들기·확인·권한 목록·지우기(12/20: apply 16분, verify 30분, 지우기 17분) |
| 11:05 | venfit-infra-central | `make precheck-preflight` | 고객사 leftovers가 끝난 뒤 시작. 도구, VPC 한도(지금 VPC + 중앙 1개), Fargate·Lambda 한도(조회만) |
| 11:05 | venfit-infra-central | `make precheck-bootstrap` | **사전 점검 추적·Access Analyzer 역할 먼저**(`create_precheck_trail=true`), 그다음 사전 점검 전용 state 버킷(`create_github_roles=false`), `backend.precheck.hcl` |
| 11:06 | venfit-infra-central | `make precheck-apply` | apply → 다시 plan(변경 0). 12/20: 56개 8분(RDS가 가장 오래 걸린다) |
| 11:14 | venfit-infra-central | `make precheck-verify` | 아래 확인 표 |
| 11:25 | venfit-infra-central | `make precheck-permissions` | 실제 쓴 권한 뽑기. bootstrap이 만든 추적·역할을 쓴다(입력 값 없음, 지우기 전에) |
| 11:31 | venfit-infra-central | `make precheck-destroy` → `make precheck-leftovers` | 지우고 남은 자원 찾기. leftovers가 사전 점검 추적·역할도 지운다. 12/20: destroy 57개 2분 |
| 11:40 | 두 레포 | 사전 점검 state 버킷 | leftovers가 알려 준 명령으로 사람이 지운다. 운영 버킷(`venfit-central-tfstate-*`)은 지우지 않는다 |

연결 시험(venfit-infra-customer `make precheck-link`)은 사전 점검에서 하지 않는다. 1/12 주 첫날 실제 구성(이 레포의 운영 계정 ↔ 고객사 교육용 계정)에서 한다. 그 전에 운영 계정에서 `make precheck-verify ENV=prod`를 돌려 `precheck-results/prod/link.env`를 만든다(아래 "연결 시험 입력").

명령 앞에 `AWS_PROFILE=<프로필>`을 붙인다. 모든 스크립트는 시작할 때 프로필과 계정 ID를 보여 주고 "이 계정이 맞습니까?"를 묻는다. `DRY_RUN=1`이면 실행할 명령만 출력한다(AWS 접속 없음).

## 사람이 채울 값

| 파일·변수 | 칸 | 값 |
|---|---|---|
| `envs/precheck.tfvars` (`envs/precheck.tfvars.example` 복사) | `aws_profile` | 개인 계정 IAM 사용자 프로필(고객사와 같은 것) |
| | `budget_emails` | 예산 알림 메일 |
| 환경 변수 | `AWS_PROFILE` | 위 프로필 |
| 환경 변수(권한 목록, 운영 계정만) | `TRAIL_ARN`, `ACCESS_ANALYZER_ROLE` | 사전 점검은 비운다(bootstrap이 만든다). 운영 계정은 그 계정의 추적과 직접 준비한 서비스 역할 ARN |

## 확인 표 (`30_verify.sh`)

| 항목 | 어떻게 | FAIL이면 먼저 볼 곳 |
|---|---|---|
| 배치 1회 실행 | 수집 배치 작업 정의의 역할·네트워크·환경 변수를 그대로 쓰고, 컨테이너만 공개 이미지 두 개로 바꾼 작업(`venfit-central-precheck`)을 한 번 돌린다(수집 이미지는 아직 없다) | `precheck-results/precheck/batch.txt`: 이미지 받기(퍼블릭 서브넷 공인 IP), 실행 역할 비밀 값 권한 |
| 중앙 DB 연결 | 배치 안 `psql`(postgres 16.16-alpine)로 접속, `sslmode=require` | DB 보안 그룹(배치 SG만 허용), RDS 관리 비밀 값 |
| 중앙 Neo4j 접속(배치 SG), 끄기 | EC2를 켜고 배치 작업 안에서 `cypher-shell`로 합성 노드 1개를 쓰고 지운 뒤 EC2를 끈다. 첫 부팅이면 Docker 설치까지 몇 분 기다린다 | 보안 그룹(배치 SG만 7687), 첫 부팅 기록 `/var/log/cloud-init-output.log`(SSM 접속). SSM에 안 뜨면 IPv6 나가기(`network.tf` egress-only 게이트웨이) |
| KMS 서명(배치 역할) | 배치 역할로 `kms:Sign`, `kms:Verify` → 봉투 형식 `manifest.json`을 bundle 버킷에 | 키 정책 `CollectorSignAndVerify`, 배치 역할 S3 쓰기 |
| 배포 API 인증 | 키 없음·틀린 키 → 401 | Lambda 로그 `/aws/lambda/venfit-central-distribution-api`. 모든 요청이 403 "requires both"면 함수 URL의 `lambda:InvokeFunction` 권한(`aws_lambda_permission.distribution_api_via_url`, 12/20) |
| 배포 API GET /manifest | 시험 고객사 키(`customer-keys`에 해시만 더한다, 기존 키는 그대로) → 200 | 비밀 값 `customer-keys` 형식 `{고객사ID: sha256(키)}` |
| 신호 금지 필드 거부 | `unit_price`가 섞인 신호 → 400 | `handler.py` 금지 필드 |
| 신호 받기 | 신호 1건 → 202, `signals/` 아래에 저장. 두 번 보내면 파일 두 개, 거부한 신호(`unit_price`)는 저장 안 됨 | Lambda 역할 `WriteSignalsAndConsent` |
| S3 서명 URL | 받은 URL로 200, 유효 300초, 서명을 바꾸면 403 | Lambda 역할 `ReadBundles`. 400 "region is wrong"이면 서명 URL을 전역 엔드포인트로 만든 것(리전 엔드포인트 클라이언트로, 12/20) |
| 서명 검증(공개 키) | `kms get-public-key` → PEM, 노트북 `openssl`로 검증. payload를 바꾸면 실패해야 통과 | 키 사양 `ECC_NIST_P256`, 봉투의 `payload`·`signature` |
| 수집 스케줄·예산 | 스케줄 상태(사전 점검은 DISABLED), 예산 있음 | |

## 배포 API v11 확인 (`make precheck-v11`)

`precheck-verify` 다음에 돌린다. 1분 안쪽이다. **venfit-central의 실제 배포 API 코드가 올라간 뒤에만** API 항목을 볼 수 있다. 자리 채움 코드가 떠 있으면 그 항목은 SKIP이고, 확인한 것으로 치지 않는다.

| 항목 | 통과 기준 |
|---|---|
| Lambda가 VPC 밖 | `VpcConfig`가 비어 있다 |
| 서명 키 | `ECC_NIST_P256`, `SIGN_VERIFY` |
| manifest 서명 | KMS 공개 키로 확인되고(ECDSA, DER), payload를 바꾸면 실패 |
| `GET /files` | 목록에 있는 키는 200·300초·해시 일치, 없는 키는 403 |
| 신호 | 같은 신호 두 번 → 새 S3 파일 두 개(전에 있던 파일은 보지 않는다), 경로에 고객사 ID 없음, `spec: []` 202, `signals: []` 400 |
| 동의 | 같은 내용 두 번 → 202와 같은 `status`, 같은 `request_id`에 다른 내용 → 409 |

동의 요청의 본문은 `request_id`(UUID), `action`(`GRANT`·`REVOKE`), `requested_at`이다. 같은 내용을 두 번 보내야 하므로 `requested_at`은 고정값을 쓴다. 다른 본문으로 시험하려면 `CONSENT_A`, `CONSENT_B`(`REQUEST_ID` 자리에 UUID가 들어간다)를 바꿔 넣는다.

## 그 밖

- 시험 매니페스트 형식은 README "배포 묶음 목록 `manifest.json` 형식 v2"다. 서명은 `MessageType = RAW`로 payload를 넘긴다(KMS가 SHA-256을 계산하므로 다이제스트를 넘긴 것과 같은 서명).
- 시험용 고객사 키·API 주소·공개 키는 `precheck-results/<환경>/link.env`, `bundle-signing.pem`에 남는다(커밋하지 않음).

## 연결 시험 입력 (1/12 주 첫날)

- 운영 계정(`ENV=prod`)의 30_verify가 만든 `precheck-results/prod/link.env`를 고객사 쪽 사람에게 건넨다(채팅·이슈에 붙이지 않는다). 고객사는 이 파일로 `make precheck-link ENV=edu`를 돌린다.
- 확인 필요: 중앙을 운영 계정에 언제 올릴지(1/12 전이어야 한다), 시험 고객사 키(`precheck-customer-a`)를 시험 뒤 `customer-keys`에서 지울지.

## 권한 목록 뽑기 (중앙 verify 뒤, 2분 남짓)

- 중앙 본체에는 추적이 없다. 그래서 `10_bootstrap.sh`가 사전 점검에서만 추적 `venfit-central-precheck-trail`(모든 리전·글로벌 서비스 관리 이벤트, S3 `venfit-central-precheck-trail-<계정 ID>`)과 역할 `service-role/AccessAnalyzerMonitorServiceRole_venfit-central`을 **맨 먼저** 만든다. state 버킷·본체 apply 전 작업까지 기록된다. 고객사 추적을 빌려 쓰지 않는다.
- 역할 권한은 IAM 사용 설명서 예시와 같다: 신뢰 주체 `access-analyzer.amazonaws.com`, `cloudtrail:GetTrail`, `iam:GenerateServiceLastAccessedDetails`, `iam:GetServiceLastAccessedDetails`, 추적 버킷 `s3:GetObject`·`s3:ListBucket`.
- `20_apply.sh`는 plan을 `precheck-results/<환경>/plan-central.json`으로 남긴다(InfraFit 비용 미리 보기 입력, 실제 비용과 비교). 계정 ID·민감 값이 들어갈 수 있어 커밋·공유하지 않는다.
- `80_permissions.sh`의 시작 시각은 `apply-times.md` 첫 줄(추적을 만든 시각)이다. `99_leftovers.sh`가 추적·역할을 지우므로 그 전에 뽑는다.
- 두 레포는 **같은 IAM 사용자**로 돌린다. 고객사를 다 지운 뒤(고객사 사전 점검 추적도 지워진 뒤)에 시작하므로 시간이 겹치지 않고, 초안에는 이 레포의 동작만 남는다.

## 지우기

- `envs/precheck.tfvars.example`에 지우기 값이 들어 있다: `db_deletion_protection = false`, `db_skip_final_snapshot = true`, `secret_recovery_window_days = 0`, `force_destroy_data = true`.
- `20_apply`·`90_destroy`가 위 지우기 값이 정확히 들어 있는지 보고, 없으면 멈춘다. 특히 `secret_recovery_window_days = 0`이 apply 때 들어가 있어야 한다(지울 때는 state의 값을 쓴다). 0이 아니면 비밀 값 `venfit-central/public-api-keys`·`customer-keys`가 30일 삭제 대기로 남아, 이 계정을 운영 계정으로 다시 쓸 때(1/12 전) 같은 이름으로 만들 수 없다.
- `90_destroy`는 destroy 뒤 `venfit-central/`로 시작하는 삭제 대기 비밀 값을 바로 지운다(복구 없이). RDS가 만든 비밀 값(`rds!db-…`)은 이름이 매번 달라 충돌하지 않는다.
- 서명 KMS 키는 7일(최소) 삭제 대기로 남는다. 별칭(`alias/venfit-central-bundle-signing`)은 destroy 때 바로 지워지므로 새 키에 같은 별칭을 붙일 수 있다. 삭제 대기 키는 별칭이 없어 충돌하지 않는다.
- **운영과 사전 점검의 state 버킷은 다르다.** 사전 점검은 `venfit-central-precheck-tfstate-<계정 ID>`, 운영은 `venfit-central-tfstate-<계정 ID>`다. 운영 버킷과 `venfit-central-github-*` 역할은 운영이 쓰므로 **지우지 않는다**. `99_leftovers.sh`도 사전 점검에서는 이 둘을 남은 자원으로 세지 않는다.
- 옛 사전 점검이 남긴 로컬 state에 운영 버킷 이름이 들어 있으면 `10_bootstrap.sh`가 로컬 목록에서만 뺀다. AWS의 버킷은 그대로다.
- `backend.precheck.hcl`이 사전 점검 버킷을 가리키지 않으면 `20_apply`·`90_destroy`가 멈춘다. `10_bootstrap`을 돌리면 새로 만든다.
- 운영 중앙이 이 계정에 떠 있으면 `10_bootstrap`·`20_apply`·`99_leftovers`가 멈춘다. 본체 자원 이름이 같기 때문이다.
- `99_leftovers.sh`는 먼저 bootstrap을 `create_precheck_trail=false`로 다시 apply해 사전 점검 추적·역할을 지운다(추적 버킷은 로그와 함께).
- 사전 점검 state 버킷은 `prevent_destroy`라 스크립트가 지우지 않는다. 마지막에 `99_leftovers.sh`가 알려 주는 명령으로 사람이 지운다.

## 미리 할 일

- 노트북: terraform 1.10 이상, AWS CLI v2, python3, openssl, curl, make (Git Bash에는 openssl·curl이 들어 있다).
- 이 레포를 main 최신으로 받는다.
