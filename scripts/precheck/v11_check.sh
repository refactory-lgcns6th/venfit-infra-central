#!/usr/bin/env bash
# 작업 지시 v11 확인(중앙): 배포 API 형식과 서명. 30_verify.sh 다음에 돌린다(그때 만든 link.env와 시험 manifest를 쓴다).
#   Lambda가 VPC 밖인지 / 서명 키 사양 / manifest 서명(ECDSA, DER) / GET /files 200·403 / 같은 신호 두 번이면 파일 두 개 / 동의 409
# venfit-central의 실제 배포 API 코드가 올라간 뒤에만 API 항목을 볼 수 있다. 자리 채움 코드면 SKIP으로 남긴다.
# 합성 데이터만 쓴다. S3에 시험 신호 3개와 동의 기록 1개가 남는다(사전 점검이 끝나면 버킷째 지운다).
# 사용: AWS_PROFILE=<프로필> scripts/precheck/v11_check.sh [--env precheck|prod] [--dry-run] [--yes]
#   CONSENT_A, CONSENT_B  동의 요청 본문 두 가지(REQUEST_ID 자리에 UUID가 들어간다). 같은 요청을 두 번 보내므로 시각은 고정값이다
# shellcheck source=scripts/precheck/lib.sh
source "$(dirname "$0")/lib.sh"
parse_args "$@"
confirm_account
set +e

CONSENT_A="${CONSENT_A:-{\"request_id\":\"REQUEST_ID\",\"action\":\"GRANT\",\"requested_at\":\"2026-12-24T06:00:00Z\"\}}"
CONSENT_B="${CONSENT_B:-{\"request_id\":\"REQUEST_ID\",\"action\":\"REVOKE\",\"requested_at\":\"2026-12-24T06:00:00Z\"\}}"
API_ITEMS=("manifest 서명(공개 키)" "GET /files 목록에 있는 키" "GET /files 목록에 없는 키" "같은 신호 두 번 → 파일 두 개" "신호 형식(spec [] 202, signals [] 400)" "동의 같은 내용 다시" "동의 다른 내용 409")
skip_api() { local n; for n in "${API_ITEMS[@]}"; do result "$n" SKIP "$1"; done; }
finish() {
  write_results "v11.md"
  [ "$FAILS" -eq 0 ] || { log "FAIL ${FAILS}개. docs/precheck.md를 본다."; exit 1; }
  exit 0
}

log "1. Lambda와 서명 키"
BUNDLE=$(tf_out bundle_bucket)
KEY_ARN=$(tf_out bundle_signing_key_arn)
vpc=$(query aws lambda get-function-configuration --function-name "${NAME_PREFIX}-distribution-api" --query '[VpcConfig.VpcId]' --output text)
spec=$(query aws kms describe-key --key-id "$KEY_ARN" --query 'KeyMetadata.[KeySpec,KeyUsage]' --output text)
if [ "$DRY_RUN" -eq 1 ]; then
  result "Lambda가 VPC 밖" SKIP "dry-run"; result "서명 키" SKIP "dry-run"
  for r in "GET /manifest" "GET /files?key=schema/precheck.json" "GET /files?key=schema/not-in-manifest.json" "POST /signals (4번)" "POST /signals/consent (3번)"; do echo "[dry-run] curl ${r}"; done
  skip_api "dry-run"; finish
fi
case "$vpc" in   # VPC에 없으면 None
  None) result "Lambda가 VPC 밖" PASS "VPC 없음" ;;
  *) result "Lambda가 VPC 밖" FAIL "${vpc:-조회 실패}. 떼는 것은 사람이 정한다" ;;
esac
if [ "$(tr -s '[:space:]' ' ' <<< "$spec")" = "ECC_NIST_P256 SIGN_VERIFY " ]; then result "서명 키" PASS "ECC_NIST_P256, SIGN_VERIFY"; else result "서명 키" FAIL "${spec:-조회 실패}"; fi

log "2. 배포 API"
[ -f "${RESULTS_DIR}/link.env" ] || { echo "link.env가 없다. make precheck-verify를 먼저 돌린다." >&2; exit 1; }
val() { sed -n "s/^$1=//p" "${RESULTS_DIR}/link.env"; }
API=$(val CENTRAL_API_URL); CID=$(val CENTRAL_CUSTOMER_ID); PEM=$(val CENTRAL_PUBLIC_KEY_PEM)
W="${RESULTS_DIR}/work-v11"; mkdir -p "$W"
umask 077
printf 'x-customer-id: %s\nx-customer-key: %s\ncontent-type: application/json\n' "$CID" "$(val CENTRAL_CUSTOMER_KEY)" > "${W}/headers"
trap 'rm -f "${W}/headers"' EXIT
call() { curl -s -m 20 -o "${W}/$1" -w '%{http_code}' -H "@${W}/headers" "${@:3}" "${API%/}$2"; }   # $1 결과 파일, $2 경로
field() { "$PY" -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get(sys.argv[2], ""))' "${W}/$1" "$2" 2>/dev/null; }

c=$(call manifest-resp.json /manifest)
[ "$c" = "200" ] || { result "GET /manifest" FAIL "${c}"; finish; }
nofile=$(call nofile.json "/files?key=schema/not-in-manifest.json")   # 자리 채움 코드에는 GET /files가 없어 404다
if [ "$nofile" = "404" ]; then skip_api "자리 채움 코드가 떠 있다. venfit-central 배포 뒤 다시 돌린다"; finish; fi
c=$(curl -s -m 20 -o "${W}/manifest.json" -w '%{http_code}' "$(field manifest-resp.json manifest_url)")
[ "$c" = "200" ] || { result "manifest_url 받기" FAIL "${c}"; finish; }

"$PY" - "$W" <<'PYEOF'
import base64, json, sys
d = sys.argv[1]
m = json.load(open(f"{d}/manifest.json", encoding="utf-8"))
p = base64.b64decode(m["payload"])
open(f"{d}/payload.bin", "wb").write(p)
open(f"{d}/payload-bad.bin", "wb").write(p[:-2] + bytes([p[-2] ^ 1]) + p[-1:])
open(f"{d}/sig.der", "wb").write(base64.b64decode(m["signature"]["value"]))
s = json.loads(p).get("schemas") or [{}]
open(f"{d}/file.txt", "w", newline="\n").write(f'{m["signature"]["alg"]}\n{s[0].get("key", "")}\n{s[0].get("sha256", "")}\n')
PYEOF
{ read -r alg; read -r key; read -r sha; } < "${W}/file.txt"
good=$(openssl dgst -sha256 -verify "$PEM" -signature "${W}/sig.der" "${W}/payload.bin" 2>&1)
bad=$(openssl dgst -sha256 -verify "$PEM" -signature "${W}/sig.der" "${W}/payload-bad.bin" 2>&1)
if [ "$alg" = "ECDSA_SHA_256" ] && [[ "$good" == *"Verified OK"* ]] && [[ "$bad" != *"Verified OK"* ]]; then result "${API_ITEMS[0]}" PASS "원본 OK, 바꾼 payload 실패"
else result "${API_ITEMS[0]}" FAIL "alg ${alg}, 원본 ${good}, 바꾼 것 ${bad}"; fi

c=$(call file.json "/files?key=${key}"); got=$(curl -s -m 20 "$(field file.json file_url)" | openssl dgst -sha256 -r | cut -c1-64)
if [ "$c" = "200" ] && [ "$(field file.json expires_in)" = "300" ] && [ "$got" = "$sha" ]; then result "${API_ITEMS[1]}" PASS "${key} 200, 300초, 해시 일치"
else result "${API_ITEMS[1]}" FAIL "${key}: ${c}, $(field file.json expires_in)초, 해시 ${got}"; fi
if [ "$nofile" = "403" ]; then result "${API_ITEMS[2]}" PASS "403"; else result "${API_ITEMS[2]}" FAIL "${nofile} (403이어야)"; fi

month=$("$PY" -c 'import datetime as d; print((d.date.today().replace(day=1) - d.timedelta(days=1)).strftime("%Y-%m"))')
body() { printf '{"signals":[{"business_no":"1234567890","item_name":"SUS 볼트 M8","spec":%s,"evidence":"goods_received","base_month":"%s"}]}' "$1" "$month" > "${W}/$2"; }
body '[{"axis":"나사 지름","value":"8","unit":"mm"}]' signal.json; body '[]' nospec.json; echo '{"signals":[]}' > "${W}/empty.json"
# 이번에 새로 생긴 파일만 본다(30_verify의 자리 채움 코드가 남긴 옛 파일은 경로에 고객사 ID가 있다). 비어 있으면 None이 나온다
keys() { aws s3api list-objects-v2 --bucket "$BUNDLE" --prefix signals/ --query 'Contents[].Key' --output text | tr -d '\r' | tr '\t' '\n' | grep -v -e '^None$' -e '^$' | LC_ALL=C sort > "${W}/$1"; }
post() { call "$1" "$2" -X POST --data-binary "@${W}/$3"; }
keys keys0.txt; a=$(post s1.json /signals signal.json); b=$(post s2.json /signals signal.json); keys keys1.txt
LC_ALL=C comm -13 "${W}/keys0.txt" "${W}/keys1.txt" > "${W}/keys-new.txt"; new=$(grep -c . "${W}/keys-new.txt")
leak=$(grep -cF "/${CID}/" "${W}/keys-new.txt")
if [ "$a$b" = "202202" ] && [ "$new" -eq 2 ] && [ "$leak" = "0" ]; then result "${API_ITEMS[3]}" PASS "새 파일 ${new}개, 경로에 고객사 ID 없음"
else result "${API_ITEMS[3]}" FAIL "응답 ${a}·${b}, 새 파일 ${new}개, 그중 고객사 ID가 든 경로 ${leak}개"; fi
a=$(post s3.json /signals nospec.json); b=$(post s4.json /signals empty.json)
if [ "$a" = "202" ] && [ "$b" = "400" ]; then result "${API_ITEMS[4]}" PASS "202, 400"; else result "${API_ITEMS[4]}" FAIL "spec [] ${a}, signals [] ${b}"; fi

rid=$("$PY" -c 'import uuid; print(uuid.uuid4())')
printf '%s' "${CONSENT_A//REQUEST_ID/$rid}" > "${W}/ca.json"; printf '%s' "${CONSENT_B//REQUEST_ID/$rid}" > "${W}/cb.json"
a=$(post c1.json /signals/consent ca.json); b=$(post c2.json /signals/consent ca.json); d=$(post c3.json /signals/consent cb.json)
if [ "$a$b" = "202202" ] && [ -n "$(field c1.json status)" ] && [ "$(field c1.json status)" = "$(field c2.json status)" ]; then result "${API_ITEMS[5]}" PASS "202, $(field c2.json status)"
else result "${API_ITEMS[5]}" FAIL "${a}·${b} (202여야)"; fi
if [ "$d" = "409" ]; then result "${API_ITEMS[6]}" PASS "409"; else result "${API_ITEMS[6]}" FAIL "${d} (409여야)"; fi
finish
