# venfit-infra-central-v2

벤핏 중앙 서버 인프라(Terraform). 기존 [venfit-infra-central](https://github.com/refactory-lgcns6th/venfit-infra-central)의 내용을 PR로 나눠 검토받고 승인받으며 옮기는 레포.

- 작업 규칙: [AGENTS.md](AGENTS.md)
- 이관이 끝날 때까지 실제 기준은 기존 레포임

벤핏 **중앙 서버** 인프라(Terraform). 벤핏이 직접 운영하는 계정(지금은 팀원 개인 AWS 계정, 서울 리전)에만 배포한다.
고객사에 설치하는 사내 벤핏 인프라는 [venfit-infra-customer](https://github.com/refactory-lgcns6th/venfit-infra-customer) 레포에 있다.

## 만드는 것

| 파일 | 자원 | 비고 |
|---|---|---|
| `network.tf` | VPC, 퍼블릭 서브넷(수집 배치), 프라이빗 서브넷(DB), 보안 그룹 | NAT 없음 |
| `rds.tf` | PostgreSQL 16.16, db.t4g.micro, 단일 AZ | `enable_central_db`(기본 true)로 끌 수 있음. 비밀번호는 RDS가 Secrets Manager에 자동 생성 |
| `s3.tf` | `raw`(크롤링·공공데이터 원문), `bundle`(Parquet 배포 묶음, `signals/<customer_ref>/` 신호, `consent/` 동의 기록) | 퍼블릭 차단, 암호화, 직전본 30일, 신호 1년, 동의 기록은 안 지움 |
| `ecr.tf` | 수집 배치 이미지 저장소 | 최근 10개만 보관 |
| `batch.tf` | ECS Fargate 작업 + EventBridge Scheduler(매일 03:00 KST) | 같은 작업으로 `migrate`도 실행. 스케줄은 `daily` 명령이 구현될 때까지 꺼 둠(`collector_schedule_enabled`, 기본 false) |
| `api.tf` | 배포 API(Lambda 함수 URL) | 고객사 키 확인 → 묶음 목록·파일 URL, 신호·동의 받기. VPC 밖, S3에만 씀 |
| `secrets.tf` | 공공 API 키, 고객사 키 자리, 고객사 가명 키(`customer-ref-hmac`) | 앞의 둘은 값을 코드에 넣지 않음. 가명 키는 Terraform이 만들고 바꾸지 않음 |
| `bedrock.tf` | 배치의 Bedrock 호출 권한(스펙 분해·스키마 생성 Claude Haiku 5.5와 대체 모델 GPT-6 Luna는 Global 추론 프로필만, 정의 임베딩 Titan Text Embeddings V2 1024차원은 서울 리전 안) | 하루 호출 상한 `spec_llm_daily_call_limit`(기본 500). 중앙 계정에서도 모델 사용 신청 필요 |
| `neo4j.tf` | 중앙 Neo4j(부품 스펙 그래프 원본): EC2 t4g.medium 1대, 시작·중지 스케줄, 주 1회 스냅샷 2개 | 매일 02:30~05:30만 켬. 비공개 서브넷, 공인 IP 없음, 접속은 SSM만. `enable_central_neo4j`로 끌 수 있음 |
| `kms.tf` | 배포 묶음 서명 키 (KMS 비대칭, ECC_NIST_P256) | 배치는 서명만, 배포 API는 공개키 읽기만 |
| `budget.tf` | 월 예산 경보(prod 30, precheck 20 USD. 실제 50·80·100% + 예측 100%) | `budget_limit_usd`, `budget_alert_thresholds` |
| `bootstrap/` | state 버킷, GitHub OIDC, plan·apply 역할, 앱 레포 배포 역할(`app_deploy.tf`). 사전 점검만 권한 목록용 추적·Access Analyzer 역할(`create_precheck_trail`, `precheck_trail.tf`) | 계정마다 맨 처음 한 번 |

표는 여기서 만들지 않는다. `venfit-central`의 마이그레이션이 만든다.

## 앱 레포와 나누는 일

- **venfit-infra-central (여기):** 상자를 만든다. ECR, Fargate 작업 정의, Lambda 함수, 스케줄.
- **중앙 앱 레포:** 내용물을 넣는다. 이미지를 빌드해 ECR에 올리고, Lambda 코드를 갱신한다.
- `lambda/distribution_api/`는 처음 만들 때 넣는 자리 채움 코드다. 실제 코드는 앱 CI가 올린다(`ignore_changes`).
- **앱 레포가 쓰는 역할**: `venfit-central-github-app-deploy`(`bootstrap/app_deploy.tf`). `venfit-central`의 `main`에서 돈 GitHub Actions만 쓸 수 있고, 배포 API 함수 코드 갱신과 배치 이미지 올리기만 된다. 새 이미지를 배치에 쓰려면 이 레포에서 `collector_image_tag`를 바꾸는 PR을 올린다.

## 배포 API 경로

모든 요청에 헤더 `x-customer-id`, `x-customer-key`가 필요하다.

형식의 정본은 `venfit-central`의 `contracts/distribution-api.md`이고, 구현은 그 레포의 `api/`가 맡는다. 이 레포의 `lambda/distribution_api/`는 자리 채움 코드라 이 형식을 모두 갖추지 않는다.

| 경로 | 하는 일 | 응답 |
|---|---|---|
| `GET /manifest` | 서명된 배포 묶음 목록(`manifest.json`)의 서명 URL | 200 `{"manifest_url": "...", "expires_in": 300}`. 받은 파일은 아래 "`manifest.json` 형식 v2" |
| `GET /files?key=<키>` | 목록에 **있는** 파일의 서명 URL | 200 `{"file_url": "...", "expires_in": 300}`. 목록에 없는 키는 403 |
| `POST /signals` | 관리자가 동의한 입고 신호 올리기 | 202 `{"received": <건수>}` |
| `POST /signals/consent` | 신호 제공 동의·철회 기록 | 202 `{"status": "GRANTED"}` 또는 `{"status": "REVOKED"}` |

오류는 `{"error": "<종류>"}`다.

| 코드 | `error` | 언제 |
|---|---|---|
| 400 | `invalid json`, `rejected` | 본문을 읽을 수 없거나 검사에 걸림. 아무것도 저장하지 않는다 |
| 401 | `unauthorized` | 고객사 ID나 키가 틀림 |
| 403 | `forbidden` | `GET /files`의 키가 목록에 없음 |
| 404 | `no bundle`, `not found` | 아직 낸 묶음이 없음, 없는 경로 |
| 409 | `conflict` | `POST /signals/consent`: 같은 `request_id`로 다른 내용이 이미 있음 |
| 413 | `too large` | 본문이 256KB를 넘음 |

### `POST /signals`

```json
{"signals": [{
  "business_no": "1234567890",
  "item_name": "SUS 볼트 M8",
  "spec": [{"axis": "나사 지름", "value": 8, "unit": "mm"}, {"axis": "재질", "value": "SUS304"}],
  "evidence": "goods_received",
  "base_month": "2026-12"
}]}
```

| 필드 | 뜻 | 검사 |
|---|---|---|
| `business_no` | 공급사 사업자번호 | 숫자 10자리(`-`는 지움) |
| `item_name` | ERP 입고 품목명 원문 | 비어 있지 않은 문자열. 공백뿐이면 400. 받은 그대로 저장한다(앞뒤 공백, 자모가 나뉜 한글도 바꾸지 않는다) |
| `spec` | 규격 목록 | `[{axis, value, unit?}]`, 10개까지. 규격이 없으면 빈 목록 `[]` |
| `spec[].axis` | 축 이름 | 비어 있지 않은 문자열. 앞뒤 공백을 지워 저장한다. 지운 뒤 겹치는 축이 있으면 400 |
| `spec[].value` | 값 | 비어 있지 않은 문자열, 숫자, 불리언. 형을 그대로 저장한다(`8`과 `"8"`은 다르다). 문자열은 앞뒤 공백을 지운다. `null`, 객체, 배열, `NaN`, 무한대는 400 |
| `spec[].unit` | 단위 | 비어 있지 않은 문자열이나 `null`. 앞뒤 공백을 지운다. 안 보내면 `null`로 저장한다 |
| `evidence` | 근거 유형 | `goods_received`(입고 완료)만 |
| `base_month` | 기준 월 | `YYYY-MM`, 이번 달까지 |

- 한 번에 1~500건, 본문 256KB까지다. `"signals": []`(빈 목록)는 400이다.
- **금지 필드가 하나라도 있으면 요청 전체를 400으로 거부한다**: `customer_name`, `customer_id`, `internal_item_name`, `item_code`, `quantity`, `unit_price`, `due_date`, `transaction_date`, `po_number`(중첩된 곳까지 본다). 표에 없는 필드도 거부한다. 거부한 요청은 아무것도 저장하지 않는다.
- **저장**: 요청마다 `signals/<customer_ref>/<받은 날 yyyy-mm-dd, KST>/<요청 ID>.json` 하나. 같은 신호가 다시 와도 새 파일로 남긴다. 중복은 수집 배치가 집계할 때 없앤다.
- **`customer_ref`**: 고객사 ID를 비밀 값 `venfit-central/customer-ref-hmac`으로 HMAC한 가명이다. 고객사 ID는 S3 경로에도 본문에도 남기지 않는다. 키는 Lambda만 읽고 **바꾸지 않는다**(바꾸면 같은 고객사가 둘로 세어진다).
- 받은 신호는 **1년** 뒤 지운다(고객사 감사 로그와 같음).
- **경로 전체**: 고객사 동기화 작업이 거래 이력에서 신호를 뽑고, 관리자가 동의한 상태일 때만 → `POST /signals` → S3 `signals/` → 배치가 읽어 중앙 RDS에 누적·판정 → 통과한 것만 다음 묶음에 넣는다.
- **배포(승격)**: 신호는 고객사 1곳만 있어도 올라온다. 수집 배치는 (사업자번호, 중앙이 판정한 품목, 정규화한 규격)마다 **현재 동의한** 서로 다른 `customer_ref`를 세고, `SIGNAL_MIN_CUSTOMERS`(변수 `signal_min_customers`, 기본 3) 이상이면 `supply_summary`로 **자동 배포**한다. 사람의 공개 승인은 없다. 기준보다 적어지면 다음 변경분에서 지운다.
- 배포하는 품목명은 고객사가 보낸 원문이 아니라 중앙이 정한 공개 품목명이다. 고객사 가명, 고객사 수, 기준 월은 배포하지 않는다.

### `POST /signals/consent`

```json
{"request_id": "6f1c1e0a-3c55-4b0e-9d3e-0c8b1b1f2a10", "action": "GRANT", "requested_at": "2026-12-24T06:00:00Z"}
```

| 필드 | 뜻 | 검사 |
|---|---|---|
| `request_id` | 고객사가 만든 요청 ID | UUID |
| `action` | 동의 또는 철회 | `GRANT` 또는 `REVOKE` |
| `requested_at` | 관리자가 요청한 시각 | 시간대가 있는 ISO 8601 시각. UTC로 맞춰 저장한다 |

- 필드는 이 세 개뿐이다. 다른 필드가 있으면 400이다. 본문은 256KB까지다.
- `consent/<request_id>.json`에 **S3 조건부 쓰기**(`If-None-Match: *`)로 한 번만 저장하고, 서버가 받은 시각과 `customer_ref`를 함께 적는다. 고객사 ID는 남기지 않는다.
- 같은 `request_id`가 다시 오면 내용을 비교한다. 같으면 처음 결과를 그대로 주고, 다르면(다른 고객사가 쓴 경우 포함) **409**다.
- 현재 상태는 배치가 정한다. 고객사마다 서버가 받은 시각이 가장 늦은 기록을 쓰고, 같으면 철회가 우선이다.
- 증빙이라 지우는 규칙을 두지 않는다. 철회하면 배치가 그 고객사의 신호를 빼고 다시 집계한다.

### 배포 API Lambda의 권한

VPC 밖에 있고 S3에만 쓴다. 중앙 DB에는 접속하지 않는다.

| 대상 | 할 수 있는 일 |
|---|---|
| `manifest.json`, `vendor/`, `graph/`, `schema/`, `term_embedding/` | 읽기(서명 URL 포함) |
| `signals/` | 쓰기만 |
| `consent/` | 쓰기, 읽기(409 비교) |
| 비밀 값 `customer-keys`, `customer-ref-hmac` | 읽기 |
| KMS 서명 키 | 공개 키 읽기만. 서명은 배치만 한다 |

버킷 목록 조회 권한이 없어 S3에 없는 파일도 404가 아니라 403으로 보인다.

- 표와 신호 집계는 `venfit-central`이 맡는다. 이 레포는 S3 접두사, 권한, 환경 변수만 만든다.

#### 시험용 모의 고객사 키 (3곳 이상)

승격 기준(3곳)을 시험하려면 모의 고객사 키를 3개 이상 넣는다. 키 원문은 커밋하지 않고, 비밀 값에는 SHA-256 해시만 넣는다.

```
# 키 원문은 각자 만들어 안전한 곳에 둔다
for c in mock-a mock-b mock-c; do printf '%s ' "$c"; openssl rand -hex 24; done
# 해시만 비밀 값에 넣는다 ({"고객사ID": "sha256(키)"} 형태)
printf '%s' '<mock-a 키>' | sha256sum
aws secretsmanager put-secret-value --secret-id venfit-central/customer-keys \
  --secret-string '{"mock-a":"<해시>","mock-b":"<해시>","mock-c":"<해시>"}'
```

- 이 명령은 사람이 실행한다(AWS를 바꾸는 명령).
- 사내 설치형 쪽은 고객사마다 키 원문을 그 계정의 `central` 비밀 값에 넣는다.

- `lambda/distribution_api/`는 자리 채움 코드다. 실제 코드는 CENTRAL 앱 CI가 올린다.

## 배포 묶음 서명

- 서명 키는 KMS 비대칭 키(`ECC_NIST_P256`, 알고리즘 `ECDSA_SHA_256`)다. 비밀 키는 KMS 밖으로 나오지 않는다.
- 수집 배치 작업 역할은 `kms:Sign`과 `kms:Verify`만 할 수 있다(변경분을 만들기 전에 직전 `manifest.json`의 서명을 확인한다). 배포 API Lambda는 `kms:GetPublicKey`만 할 수 있다. 계정 관리자는 키를 관리만 하고 서명은 못 한다.
- 배치 컨테이너는 환경 변수 `SIGNING_KEY_ID`(키 ARN)로 키를 찾는다.
- 공개키 받기 (고객사 동기화 작업에 넣어 둔다):
  ```
  aws kms get-public-key --key-id alias/venfit-central-bundle-signing \
    --query PublicKey --output text | base64 -d > bundle-signing.der
  openssl ec -pubin -inform DER -in bundle-signing.der -out bundle-signing.pem
  ```

### 배포 묶음 목록 `manifest.json` 형식 v2 (작업 지시 v11)

목록은 이 파일 **하나**다. 그래프용 `graph/manifest.json`은 따로 두지 않는다. 만드는 코드는 `venfit-central`의 배치가 맡는다.

```json
{
  "payload": "<base64: 서명한 바이트 그대로>",
  "signature": {"alg": "ECDSA_SHA_256", "key_id": "<KMS 키 ARN>", "value": "<base64: DER 서명>"}
}
```

받는 쪽은 `payload`를 base64로 푼 **바이트 그대로** 서명을 확인한다. JSON을 다시 만들어 확인하지 않는다. KMS `Sign`은 원문을 4KB까지만 받으므로 배치는 SHA-256을 먼저 계산해 `MessageType = DIGEST`로 서명한다.

`payload` 안쪽:

```json
{
  "bundle_version": 12,
  "created_at": "2027-01-11T18:00:00Z",
  "schemas": [{"spec_type": "bolt", "key": "schema/bolt.json", "sha256": "..."}],
  "datasets": {
    "vendor": {
      "full": {"version": 1, "key": "vendor/full-v1.tar", "sha256": "..."},
      "deltas": [{"version": 2, "key": "vendor/delta-v2.tar", "sha256": "..."}]
    },
    "graph": {
      "full": {"version": 1, "key": "graph/base-v1.dump", "sha256": "...",
               "labels": ["Part", "Spec"], "relationship_types": ["HAS_SPEC"],
               "node_count": 8, "relationship_count": 3},
      "deltas": [{"version": 2, "key": "graph/delta-v2.cypher", "sha256": "...",
                  "node_count": 9, "relationship_count": 4}]
    },
    "term_embedding": {
      "model_id": "amazon.titan-embed-text-v2:0", "dimension": 1024,
      "full": {"version": 1, "key": "term_embedding/full-v1.parquet", "sha256": "..."},
      "deltas": []
    }
  }
}
```

- `bundle_version`과 데이터셋의 `version`은 정수다. 데이터셋마다 버전이 따로 늘어나므로 바뀌지 않은 데이터셋은 그대로 둔다.
- `deltas`는 `full.version + 1`부터 빠짐없이 순서대로다.
- `graph.deltas[]`의 수는 **그 변경분까지 적용한 뒤**의 노드·관계 수다. 새 라벨이나 관계 종류가 생기면 `full`의 목록에도 더한다.
- `term_embedding`은 변경분이 없다. 바뀌면 `full`을 통째로 바꾼다. `model_id`·`dimension`이 고객사 설정과 다르면 고객사가 받지 않는다.

| 파일 | 내용 |
|---|---|
| `vendor/full-vN.tar` | 업체 정보 전체. 압축하지 않은 tar 안에 표마다 `<표>.parquet` |
| `vendor/delta-vN.tar` | v(N-1) → vN 변경분. `<표>.upsert.parquet`, `<표>.delete.parquet` |
| `graph/base-vN.dump` | 기준 덤프(`neo4j-admin database dump neo4j`). 고객사 첫 설치 때 한 번 |
| `graph/delta-vN.cypher` | v(N-1) → vN 변경분. 한 줄에 한 문장 |
| `term_embedding/full-vN.parquet` | 정의 임베딩 전체 |
| `schema/<스펙 종류>.json` | 스펙별 스키마 |

- 이미 낸 파일은 같은 이름으로 덮지 않는다. 고객사가 받는 중일 수 있다. 파일을 모두 올린 뒤 `manifest.json`을 마지막에 바꾼다.
- 지우는 규칙은 `deltas/`(옛 경로) 90일뿐이라 **위 경로의 파일은 저절로 지워지지 않는다.** 그래프는 고객사 볼륨이 고장 나면 기준 덤프부터 다시 채우므로 남아 있어야 한다.
- 변경분 Cypher 규칙(허용 문장, 라벨)은 받는 쪽인 [venfit-deploy `apps/neo4j/README.md`](https://github.com/refactory-lgcns6th/venfit-deploy/blob/main/apps/neo4j/README.md)에 있다. 고객사 파드가 검사하고, 어긋나면 적재하지 않는다.

### 그래프와 임베딩 만들기 (작업 지시 v10)

변경분은 수집 배치가 만들고(앱 코드는 이 레포 밖), 기준 덤프는 첫 설치 때 사람이 뜬다(아래).

배치가 하는 순서
1. 서로 다른 스펙 값만 한 번씩 LLM으로 분해한다. `SPEC_MODEL_ID`와 스키마 생성(스펙 종류마다 한 번)용 `SCHEMA_MODEL_ID` 모두 Haiku 5.5다. Haiku가 장애일 때만 `FALLBACK_MODEL_ID`(GPT-6 Luna, Bedrock)를 쓴다. 정의 임베딩은 `EMBEDDING_MODEL_ID`(Titan V2)를 `EMBEDDING_DIMENSIONS`(1024)로 부르고, 고객사와 같아야 한다. 하루 호출은 임베딩까지 합쳐서 `SPEC_LLM_DAILY_CALL_LIMIT`를 넘지 않는다. LLM에 보내는 것은 공개 스펙 문자열뿐이다. Global 추론이라 해외 리전에서 처리될 수 있다. 임베딩에는 고객사가 동의한 입고 품목명도 보내고, 서울 리전 안에서만 처리한다.
2. LLM 결과를 먼저 **중앙 RDS**에 저장한다(정본).
3. RDS를 읽어 Cypher(`MERGE`·`SET`·`DETACH DELETE`)를 조립하고 중앙 Neo4j(`NEO4J_URI`, `NEO4J_USER`, `NEO4J_PASSWORD`)에 쓴다.
4. 변경분을 올린 뒤 서명한 `manifest.json`을 마지막에 올린다.

**기준 덤프는 고객사에 처음 설치할 때 한 번만 만든다**(사용자 결정 2026-12-22). 그 시점의 중앙 그래프를 담는다. 고객사는 데이터를 디스크에 남기고, 그 뒤로는 새 변경분만 받는다. 그래서 배치는 변경분만 만들고, 덤프는 사람이 뜬다.

Community 덤프는 DB를 멈추고 그 서버 디스크에서 떠야 한다. 배치가 돌지 않을 때 SSM으로 중앙 EC2에 들어가 뜬다(N은 지금 그래프 버전, `<이미지>`는 `neo4j.tf`의 `neo4j_image`).

```
sudo docker stop neo4j
sudo mkdir -p /var/lib/venfit-neo4j/dump && sudo chown 7474:7474 /var/lib/venfit-neo4j/dump
sudo docker run --rm --user 7474:7474 -v /var/lib/venfit-neo4j/data:/data -v /var/lib/venfit-neo4j/dump:/dump <이미지> neo4j-admin database dump neo4j --to-path=/dump
sudo mv /var/lib/venfit-neo4j/dump/neo4j.dump /var/lib/venfit-neo4j/dump/base-vN.dump
sudo docker start neo4j
```

이어서 묶음 버킷에 올린다(`<버킷>`은 `terraform output -raw bundle_bucket`). 마지막 줄의 sha256은 `manifest.json`의 `datasets.graph.full`에 적는다.

```
sudo env AWS_USE_DUALSTACK_ENDPOINT=true aws s3api put-object --region ap-northeast-2 --bucket <버킷> --key graph/base-vN.dump --body /var/lib/venfit-neo4j/dump/base-vN.dump --if-none-match '*'
sudo sha256sum /var/lib/venfit-neo4j/dump/base-vN.dump
```

- `AWS_USE_DUALSTACK_ENDPOINT=true`를 빼면 안 된다. 이 서버는 IPv6로만 나가는데 S3 기본 주소는 IPv4뿐이다.
- `--if-none-match '*'`는 같은 이름이 이미 있으면 412로 거부한다(이미 낸 덤프를 덮지 않는다).
- 서버 역할은 `graph/base-v*.dump` 쓰기만 할 수 있다. 읽기·목록·지우기는 안 된다. 한 번에 올리는 방식이라 5GB까지다.
- 나중에 기준 덤프를 새로 내면(변경분이 아주 많이 쌓였을 때 등) 고객사 파드가 알아서 처음부터 다시 넣는다.

## 중앙 Neo4j (`neo4j.tf`, 작업 지시 v10)

부품 스펙 그래프의 원본이다. **정본은 중앙 RDS**라, 이 서버가 없어져도 배치가 RDS를 읽어 다시 채운다.

- 이미지 `neo4j:5.26.35-community`(다이제스트 고정). venfit-deploy `versions.env`와 같은 값이다. 덤프 때문에 고객사·중앙·로컬 버전을 함께 올린다.
- 켜는 시간: 매일 02:30 시작(배치 30분 전), 05:30 중지(`neo4j_start_schedule`, `neo4j_stop_schedule`). `collector_schedule_enabled = false`(지금 기본값)면 시작만 멈추고 중지는 살아 있다. 그동안 Neo4j가 필요하면 손으로 켠다: `aws ec2 start-instances --instance-ids $(terraform output -raw neo4j_instance_id)`
- 접속: 7687은 수집 배치 보안 그룹에서만. 사람은 SSM으로만 들어간다(키 페어 없음): `aws ssm start-session --target $(terraform output -raw neo4j_instance_id)`
- 네트워크: 공인 IP·NAT·인터페이스 엔드포인트가 없다. 밖으로는 IPv6 나가기 전용 게이트웨이로만 나간다. **IPv4 주소만 있는 곳은 부를 수 없다**(예: GitHub).
- 계정은 비밀 값 `venfit-central/neo4j-auth`(`username`, `password`). Terraform `random_password`가 만들어 state에도 남는다. 비밀번호를 바꾸면 서버도 `terraform apply -replace='aws_instance.neo4j[0]'`로 다시 만든다.
- 백업: 매주 일요일 06:00(KST) EBS 스냅샷, 2개 보관(DLM). 지울 때 남은 스냅샷은 `terraform destroy`가 지우지 않으므로 `99_leftovers.sh`로 찾아 지운다.
- AMI와 시작 스크립트가 바뀌어도 서버를 자동으로 바꾸지 않는다(`ignore_changes`).

## 처음 시작하는 순서 (계정 만든 뒤)

사전 점검(12/20에 끝냄. venfit-infra-customer와 같은 개인 계정, 고객사를 지운 뒤 만들고 같은 날 지움)은 [docs/precheck.md](docs/precheck.md)의 `make precheck-*` 명령으로 한다(`envs/precheck.tfvars.example`, `scripts/precheck/`). 아래는 운영 계정 순서다.

> 이 레포에는 아직 plan·apply 워크플로와 AWS 연결 값이 없다. 4번의 GitHub 설정과 6·7번의 plan 댓글, **Run workflow**는 지금 기존 레포에서만 된다(아래 "기준 레포를 바꿀 때 챙길 것").


1. 루트 계정에 MFA를 걸고, 루트 액세스 키는 만들지 않는다.
2. 콘솔에서 Terraform용 IAM 사용자를 만들고 노트북에 프로필 `venfit-central`로 등록한다.
3. bootstrap (로컬 state):
   ```
   cd bootstrap
   terraform init
   terraform apply -var aws_profile=venfit-central
   ```
   출력값 `state_bucket`, `plan_role_arn`, `apply_role_arn`, `app_deploy_role_arn`을 적어 둔다.
4. GitHub 레포 설정 → Secrets and variables → Actions. 이 레포는 공개라 로그를 누구나 볼 수 있다. 메일과 계정 번호가 들어 있는 값은 Variable이 아니라 Secret에 넣는다.
   - 레포 Secret: `TF_STATE_BUCKET=<state_bucket>`, `AWS_PLAN_ROLE_ARN=<plan_role_arn>`, `BUDGET_EMAILS=["메일"]`
   - Environment `central` Secret: `AWS_APPLY_ROLE_ARN=<apply_role_arn>`
   - 레포 변수: `AWS_REGION=ap-northeast-2`, `AWS_CONNECTED=true`(plan·apply를 켜는 값. Secret을 모두 넣은 뒤 마지막에 넣는다)
   - **`venfit-central` 레포**의 Secret: `AWS_DEPLOY_ROLE_ARN=<app_deploy_role_arn>`(공개 로그에 계정 번호가 찍히지 않게 Variable이 아니라 Secret)
5. 본체:
   ```
   cp backend.hcl.example backend.hcl        # 버킷 이름 채움
   cp terraform.tfvars.example terraform.tfvars
   terraform init -backend-config=backend.hcl
   terraform plan
   ```
6. 이후는 PR로만 바꾼다. PR에서 plan 결과가 댓글로 달린다.
7. 적용은 main 병합 후 Actions → terraform → **Run workflow**(main)를 직접 눌렀을 때만 된다. 병합만으로는 AWS가 바뀌지 않는다.
8. 첫 apply 직후 배포 API에는 자리 채움 코드가 들어 있다. `venfit-central`에서 실제 코드를 올린 다음에 고객사 키를 넣는다.

## GitHub 설정 (현재)

- Environment `central`(기존 레포에만 있다): main 브랜치에서만 배포 가능. apply 역할은 이 Environment에서만 쓸 수 있다(OIDC 조건).
- **OIDC `sub` 형식**: 2026-07-15 이후에 만든 레포는 `repo:소유자@ID/레포@ID:...`를 쓴다([GitHub 문서](https://docs.github.com/en/actions/reference/security/oidc)). bootstrap의 `github_subject_prefix`, `app_github_subject_prefix`가 이 값이다. 레포를 새로 만들거나 옮기면 `gh api repos/<소유자>/<레포>/actions/oidc/customization/sub`의 `sub_claim_prefix`로 바꾼다.
- **main은 PR로만 바뀐다.** 자동 검사 `check`, `pr-rules`와 리뷰 승인 1명이 필수이고, 리뷰 대화를 모두 해결해야 병합할 수 있다. Environment 승인자 지정은 아직 걸지 않았다. apply는 기존 레포의 main에서 수동 실행으로만 한다.

## 계정 연결 전에도 되는 것

PR마다 `terraform fmt`, `validate`, `tflint`와 보안 설정 검사(Trivy 0.77.0, HIGH·CRITICAL)가 돈다(AWS 접속 없음). 받아 들이기로 한 보안 항목은 `.trivyignore`에 이유와 함께 적는다. 기존 레포의 plan·apply 작업은 레포 변수 `AWS_CONNECTED`가 `true`가 아니면 건너뛴다.

```
terraform init -backend=false
terraform validate
```

## 지킬 것

- 루트 계정 키로 배포하지 않는다. CI는 OIDC 역할만 쓴다.
- `*.tfvars`, `backend.hcl`, `*.tfstate`는 커밋하지 않는다(.gitignore).
- 비밀 값은 Secrets Manager에만 넣는다.
  ```
  aws secretsmanager put-secret-value --secret-id venfit-central/public-api-keys --secret-string '{"data_go_kr":"..."}'
  ```
- 시연이 끝나면 `db_deletion_protection = false`로 바꾸고 `terraform destroy`. state 버킷은 bootstrap에서 따로 지운다.
- 같은 날 만들고 지우는 사전 점검에서만 아래 값을 바꾼다(기본값은 본 배포용, 안전한 쪽).

  | 변수 | 기본 | 사전 점검 | 하는 일 |
  |---|---|---|---|
  | `secret_recovery_window_days` | 30 | 0 | 비밀 값을 바로 지운다. 30이면 30일 동안 같은 이름으로 다시 못 만든다 |
  | `force_destroy_data` | false | true | S3 버킷(객체·버전 포함)과 ECR 저장소(이미지 포함)를 비우고 지운다 |
  | `db_skip_final_snapshot` | false | true | 최종 스냅샷을 남기지 않는다. 이름(`venfit-central-db-final`)이 고정이라 남으면 다시 만들 때 충돌한다 |
  | `db_deletion_protection` | true | false | 삭제 보호 |
  | bootstrap `create_github_roles` | true | false | GitHub OIDC 공급자·역할을 만들지 않고 state 버킷만 만든다 |
  | bootstrap `state_bucket_label` | tfstate | precheck-tfstate | 사전 점검 state 버킷을 운영 버킷과 나눈다 |
  | bootstrap `create_precheck_trail` | false | true | 권한 목록용 추적(S3)·Access Analyzer 역할. 10_bootstrap이 먼저 만들고 99_leftovers가 지운다 |

- 서명 KMS 키는 지워도 7일(최소) 동안 삭제 대기로 남는다. 별칭은 바로 지워져 다시 만들 수 있다.

## 예상 비용 (서울, 50일)

약 $45~55. RDS t4g.micro 약 $30, 저장소 약 $5, 공인 IP 약 $6, Fargate·S3·Lambda 약 $10 이하. 스펙 분해 Bedrock(Haiku 5.5)은 하루 상한 500회 기준 월 $3 안팎(대부분은 첫 실행 때만 분해). 스키마 생성은 스펙 종류마다 한 번이라 적다.
중앙 Neo4j는 월 약 $7~8(하루 3시간 EC2 $3.9, 디스크 30GB $2.7, 스냅샷 $1 이하).
**합치면 한 달 약 $35~40으로 월 예산 알림($30)을 넘을 수 있다.** 알림 금액은 그대로 둔다(작업 지시 v10).
NAT와 인터페이스 엔드포인트를 두지 않아 고정비를 줄였다.

## 기준 레포를 바꿀 때 챙길 것

- PR의 plan 댓글과 수동 apply(기존 `terraform.yml`의 `plan`·`apply` 작업): AWS에 접속하므로 처음 구성에서 뺌. PR로 검토받고 옮김
- Secret `AWS_PLAN_ROLE_ARN`·`TF_STATE_BUCKET`, Variable `AWS_CONNECTED`·`AWS_REGION`, Environment `central`
- AWS 역할이 믿는 레포 주소(`bootstrap`의 `github_subject_prefix`): 기존 레포로 고정돼 있음
