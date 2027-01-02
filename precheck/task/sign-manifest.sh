#!/bin/sh
# 사전 점검 배치 컨테이너 2: 시험용 manifest를 만들어 KMS로 서명하고 bundle 버킷에 올린다(aws-cli 이미지).
# 형식은 README "배포 묶음 목록 manifest.json 형식 v2"다. 합성 스키마 파일 하나만 담는다(GET /files 시험용).
# 서명: 수집 배치 작업 역할로 kms:Sign(ECDSA_SHA_256). MessageType RAW로 payload를 그대로 넘기면
#       KMS가 SHA-256을 계산해 서명한다(DIGEST로 다이제스트를 넘긴 것과 같은 서명). payload가 작아 원문 크기 제한(4KB) 안이다.
# 마지막 줄에 SIGN_OK 또는 SIGN_FAIL을 찍는다.
set -eu
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
printf '{"precheck":true}' > /tmp/schema.json
sha=$(sha256sum /tmp/schema.json | cut -c1-64)
aws s3 cp /tmp/schema.json "s3://${BUNDLE_BUCKET}/schema/precheck.json" --content-type application/json
printf '{"bundle_version":1,"created_at":"%s","datasets":{},"schemas":[{"key":"schema/precheck.json","sha256":"%s","spec_type":"precheck"}]}' "$now" "$sha" > /tmp/payload.json
if ! sig=$(aws kms sign --key-id "$SIGNING_KEY_ID" --message fileb:///tmp/payload.json --message-type RAW \
             --signing-algorithm ECDSA_SHA_256 --query Signature --output text); then
  echo SIGN_FAIL
  exit 1
fi
# 배치는 변경분을 만들기 전에 직전 manifest의 서명을 확인한다. 같은 역할로 kms:Verify가 되는지 본다
printf '%s' "$sig" | base64 -d > /tmp/sig.der
valid=$(aws kms verify --key-id "$SIGNING_KEY_ID" --message fileb:///tmp/payload.json --message-type RAW \
          --signing-algorithm ECDSA_SHA_256 --signature fileb:///tmp/sig.der --query SignatureValid --output text) || true
if [ "$valid" != "True" ]; then
  echo SIGN_FAIL
  exit 1
fi
payload=$(base64 -w0 /tmp/payload.json)
printf '{"payload":"%s","signature":{"alg":"ECDSA_SHA_256","key_id":"%s","value":"%s"}}' "$payload" "$SIGNING_KEY_ID" "$sig" > /tmp/manifest.json
aws s3 cp /tmp/manifest.json "s3://${BUNDLE_BUCKET}/manifest.json" --content-type application/json
echo SIGN_OK
