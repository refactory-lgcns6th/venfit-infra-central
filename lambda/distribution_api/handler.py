"""배포 API 자리 채움 코드 (실제 구현은 CENTRAL 앱 레포 api/).

모든 요청에 헤더 x-customer-id, x-customer-key 가 필요하다.
고객사 키는 Secrets Manager에 {고객사ID: sha256(키)} 형태로 둔다.

GET  /manifest  변경분 받기. 응답 {"manifest_url": "<5분짜리 S3 서명 URL>", "expires_in": 300}
POST /signals   관리자가 승인한 신호 올리기 (아키텍처 v2.2). 신호 하나는 다섯 필드와 신호 ID다.
                {"signals": [{
                    "business_no": "1234567890",                       사업자번호 10자리
                    "item_concept": "육각 볼트",                        표준 품목 개념(용어집 기준)
                    "spec": {"axis": "나사 지름", "value": "M8"},       표준 규격 축 + 값
                    "evidence": "goods_received",                      근거 유형: 입고 완료만
                    "base_month": "2026-12",                           기준 월
                    "signal_id": "<sha256 64자리>"                      다섯 필드의 해시(안 보내면 서버가 만든다)
                }]}
                고객사명·고객사 ID·사내 품목명·품목 코드·수량·단가·납기·거래일·발주 번호가
                하나라도 있으면 요청 전체를 거부한다. 이 밖의 필드도 거부한다.
                같은 신호 ID는 한 번만 저장한다: signals/<고객사ID>/<받은 날(KST)>/<신호 ID>.json
"""
import base64
import datetime
import hashlib
import hmac
import json
import os
import re
from concurrent.futures import ThreadPoolExecutor

import boto3
from botocore.config import Config
from botocore.exceptions import ClientError

# 서명 URL은 리전 엔드포인트(<버킷>.s3.<리전>.amazonaws.com)로 만든다. 기본 클라이언트는 전역 엔드포인트
# (<버킷>.s3.amazonaws.com)로 서명해, 새로 만든 서울 버킷에서 "region is wrong; expecting us-east-1"(400)이 났다(12/20).
_REGION = os.environ.get("AWS_REGION", "ap-northeast-2")
s3 = boto3.client(
    "s3",
    region_name=_REGION,
    endpoint_url=f"https://s3.{_REGION}.amazonaws.com",
    config=Config(signature_version="s3v4", max_pool_connections=32, s3={"addressing_style": "virtual"}),
)
sm = boto3.client("secretsmanager")
BUCKET = os.environ["BUNDLE_BUCKET"]
TTL = int(os.environ.get("URL_TTL_SECONDS", "300"))
SIGNALS_PREFIX = os.environ.get("SIGNALS_PREFIX", "signals/")

SIGNAL_FIELDS = {"business_no", "item_concept", "spec", "evidence", "base_month"}
SPEC_FIELDS = {"axis", "value"}
EVIDENCE_TYPES = {"goods_received"}  # 입고 완료
# 하나라도 있으면 요청 전체를 거부한다(고객사 거래 정보는 중앙으로 올리지 않는다)
FORBIDDEN_FIELDS = {
    "customer_name", "customer_id", "internal_item_name", "item_code", "quantity",
    "unit_price", "due_date", "transaction_date", "po_number",
}
MAX_SIGNALS = 500
MAX_BODY_BYTES = 256 * 1024
SIGNAL_ID = re.compile(r"^[0-9a-f]{64}$")
KST = datetime.timezone(datetime.timedelta(hours=9))
BUSINESS_NO = re.compile(r"^\d{10}$")
BASE_MONTH = re.compile(r"^(\d{4})-(0[1-9]|1[0-2])$")
MAX_TEXT_LEN = 100

_keys = None


def _customer_keys():
    global _keys
    if _keys is None:
        raw = sm.get_secret_value(SecretId=os.environ["CUSTOMER_KEYS_SECRET"]).get("SecretString") or "{}"
        _keys = json.loads(raw)
    return _keys


def _resp(code, body):
    return {"statusCode": code, "headers": {"content-type": "application/json"}, "body": json.dumps(body, ensure_ascii=False)}


def _authorized_customer(headers):
    cid, key = headers.get("x-customer-id", ""), headers.get("x-customer-key", "")
    want = _customer_keys().get(cid)
    got = hashlib.sha256(key.encode()).hexdigest()
    if not cid or not want or not hmac.compare_digest(want, got):
        return None
    return cid


def _get_manifest():
    url = s3.generate_presigned_url("get_object", Params={"Bucket": BUCKET, "Key": "manifest.json"}, ExpiresIn=TTL)
    return _resp(200, {"manifest_url": url, "expires_in": TTL})


def _forbidden_keys(value):
    """중첩된 곳까지 금지 필드 이름을 찾는다."""
    found = set()
    if isinstance(value, dict):
        found |= FORBIDDEN_FIELDS & set(value)
        for v in value.values():
            found |= _forbidden_keys(v)
    elif isinstance(value, list):
        for v in value:
            found |= _forbidden_keys(v)
    return found


def _text(value):
    return isinstance(value, str) and 1 <= len(value.strip()) <= MAX_TEXT_LEN


def _validate_signals(payload, now):
    """다섯 필드(와 신호 ID)만 남았는지 확인한다. 문제가 있으면 (None, 이유)를 돌려준다."""
    forbidden = _forbidden_keys(payload)
    if forbidden:
        return None, f"금지 필드가 있어 전체를 거부한다: {', '.join(sorted(forbidden))}"
    if not isinstance(payload, dict) or set(payload) != {"signals"}:
        return None, "본문은 signals 하나만 담아야 한다"
    signals = payload["signals"]
    if not isinstance(signals, list) or not 1 <= len(signals) <= MAX_SIGNALS:
        return None, f"signals는 1~{MAX_SIGNALS}개 목록이어야 한다"
    clean = []
    for i, s in enumerate(signals):
        if not isinstance(s, dict) or set(s) - {"signal_id"} != SIGNAL_FIELDS:
            return None, f"signals[{i}]: 필드는 {', '.join(sorted(SIGNAL_FIELDS))} 다섯 개와 signal_id만 쓴다"
        bno = s["business_no"]
        if not isinstance(bno, str) or not BUSINESS_NO.match(bno.replace("-", "")):
            return None, f"signals[{i}].business_no: 사업자번호 10자리여야 한다"
        if not _text(s["item_concept"]):
            return None, f"signals[{i}].item_concept: 1~{MAX_TEXT_LEN}자 문자열이어야 한다"
        spec = s["spec"]
        if not isinstance(spec, dict) or set(spec) != SPEC_FIELDS or not all(_text(spec[k]) for k in SPEC_FIELDS):
            return None, f"signals[{i}].spec: axis, value 두 문자열이어야 한다"
        if not isinstance(s["evidence"], str) or s["evidence"] not in EVIDENCE_TYPES:
            return None, f"signals[{i}].evidence: {', '.join(sorted(EVIDENCE_TYPES))}(입고 완료)만 받는다"
        month = s["base_month"]
        if not isinstance(month, str) or not BASE_MONTH.match(month) or month > f"{now:%Y-%m}":
            return None, f"signals[{i}].base_month: YYYY-MM 형식, 이번 달 이전이어야 한다"
        signal = {
            "business_no": bno.replace("-", ""),
            "item_concept": s["item_concept"].strip(),
            "spec": {"axis": spec["axis"].strip(), "value": spec["value"].strip()},
            "evidence": s["evidence"],
            "base_month": month,
        }
        # 신호 ID는 내용의 해시여야 한다. 다르면 다른 신호가 같은 ID를 차지해 저장되지 않을 수 있다
        sid = _signal_hash(signal)
        if "signal_id" in s and (not isinstance(s["signal_id"], str) or not SIGNAL_ID.match(s["signal_id"]) or s["signal_id"] != sid):
            return None, f"signals[{i}].signal_id: 다섯 필드의 sha256(README의 계산 방법)과 다르다"
        clean.append({"signal_id": sid, **signal})
    return clean, None


def _signal_hash(signal):
    """다듬은 다섯 필드를 키 순서대로 JSON(ensure_ascii=False)으로 적은 UTF-8의 sha256."""
    return hashlib.sha256(json.dumps(signal, ensure_ascii=False, sort_keys=True).encode("utf-8")).hexdigest()


def _post_signals(event, cid):
    body = event.get("body") or ""
    if event.get("isBase64Encoded"):
        body = base64.b64decode(body).decode("utf-8")
    if len(body.encode("utf-8")) > MAX_BODY_BYTES:
        return _resp(413, {"error": "too large"})
    try:
        payload = json.loads(body)
    except ValueError:
        return _resp(400, {"error": "invalid json"})

    now = datetime.datetime.now(datetime.timezone.utc)
    signals, reason = _validate_signals(payload, now)
    if signals is None:
        return _resp(400, {"error": "rejected", "reason": reason})

    # 한 요청 안의 같은 신호는 하나로 줄인다
    items = {x["signal_id"]: x for x in signals}
    with ThreadPoolExecutor(16) as pool:
        created = sum(pool.map(lambda x: _store_signal(cid, x, now), items.values()))
    batch_hash = hashlib.sha256("".join(sorted(items)).encode()).hexdigest()
    return _resp(202, {"accepted": len(items), "stored": created, "duplicates": len(items) - created, "id": batch_hash})


def _put_once(key, body):
    """없을 때만 쓴다(S3 조건부 쓰기). 이미 있으면 덮지 않고 False."""
    for attempt in range(3):
        try:
            s3.put_object(Bucket=BUCKET, Key=key, Body=json.dumps(body, ensure_ascii=False).encode("utf-8"),
                          ContentType="application/json", IfNoneMatch="*")
            return True
        except ClientError as e:
            code = e.response.get("Error", {}).get("Code")
            if code == "PreconditionFailed":
                return False
            if code != "ConditionalRequestConflict" or attempt == 2:  # 같은 신호가 동시에 들어오면 다시 해 본다
                raise


def _store_signal(cid, signal, now):
    """같은 신호 ID는 날짜가 달라도 한 번만 저장한다. 새로 저장했으면 True.

    폴더에 날짜가 있어 객체 이름만으로는 다른 날 다시 온 것을 못 막는다. 그래서 표식(_ids)을 먼저 쓴다.
    표식에는 처음 받은 날을 적어 둔다. 표식만 쓰고 멈춘 경우는 다시 보낼 때 그 날짜로 이어서 저장한다.
    """
    sid = signal["signal_id"]
    marker = f"{SIGNALS_PREFIX}_ids/{cid}/{sid}"
    day = f"{now.astimezone(KST):%Y-%m-%d}"
    if not _put_once(marker, {"day": day}):
        day = json.loads(s3.get_object(Bucket=BUCKET, Key=marker)["Body"].read())["day"]
    # 고객사는 객체 경로로만 구분한다. 본문에는 다섯 필드와 신호 ID, 받은 시각만 둔다
    return _put_once(f"{SIGNALS_PREFIX}{cid}/{day}/{sid}.json", {"received_at": now.isoformat(), **signal})


def handler(event, _context):
    h = {k.lower(): v for k, v in (event.get("headers") or {}).items()}
    cid = _authorized_customer(h)
    if cid is None:
        return _resp(401, {"error": "unauthorized"})

    method = ((event.get("requestContext") or {}).get("http") or {}).get("method", "GET")
    path = event.get("rawPath", "/")

    if method == "GET" and path == "/manifest":
        return _get_manifest()
    if method == "POST" and path == "/signals":
        return _post_signals(event, cid)
    return _resp(404, {"error": "not found"})
