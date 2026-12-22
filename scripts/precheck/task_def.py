#!/usr/bin/env python3
"""수집 배치 작업 정의(Terraform)를 바탕으로 사전 점검용 작업 정의를 만든다(30_verify.sh가 쓴다).

수집 이미지는 아직 없으므로(CENTRAL 앱 레포), 역할·네트워크·환경 변수·DB 비밀 값·로그는 그대로 두고
컨테이너만 공개 이미지로 바꾼다.
  db-check : postgres 이미지, precheck/task/db-check.sh (중앙 DB 접속)
  sign     : aws-cli 이미지, precheck/task/sign-manifest.sh (KMS 서명 + bundle 버킷에 manifest)
  neo4j-check : neo4j 이미지, precheck/task/neo4j-check.sh (중앙 Neo4j 7687 접속)
비밀 값은 DB·Neo4j 자격 증명만 넘긴다(공공 API 키 비밀 값은 사전 점검에서 비어 있어 넘기면 작업이 시작되지 않는다).

사용: aws ecs describe-task-definition ... | task_def.py <family> <db 이미지> <sign 이미지> <db 스크립트> <sign 스크립트> <neo4j 이미지> <neo4j 스크립트>
"""
import json
import sys


def main():
    family, db_image, sign_image, db_script, sign_script, neo_image, neo_script = sys.argv[1:8]
    src = json.load(sys.stdin)["taskDefinition"]
    base = src["containerDefinitions"][0]
    env = base.get("environment", [])
    db_secrets = [s for s in base.get("secrets", []) if s["name"] == "DB_CREDENTIALS"]
    log = base["logConfiguration"]

    def logcfg(prefix):
        opts = dict(log["options"])
        opts["awslogs-stream-prefix"] = prefix
        return {"logDriver": log["logDriver"], "options": opts}

    # 중앙 Neo4j(enable_central_neo4j)가 있을 때만: 배치 보안 그룹에서 bolt 7687 접속
    neo_secrets = [s for s in base.get("secrets", []) if s["name"] in ("NEO4J_USER", "NEO4J_PASSWORD")]
    has_neo4j = any(e["name"] == "NEO4J_URI" for e in env) and len(neo_secrets) == 2

    with open(db_script, encoding="utf-8") as f:
        db_cmd = f.read()
    with open(sign_script, encoding="utf-8") as f:
        sign_cmd = f.read()

    out = {
        "family": family,
        "taskRoleArn": src["taskRoleArn"],
        "executionRoleArn": src["executionRoleArn"],
        "networkMode": src["networkMode"],
        "requiresCompatibilities": ["FARGATE"],
        "cpu": src["cpu"],
        "memory": src["memory"],
        "runtimePlatform": src.get("runtimePlatform", {"operatingSystemFamily": "LINUX", "cpuArchitecture": "X86_64"}),
        "containerDefinitions": [
            {
                "name": "db-check",
                "image": db_image,
                "essential": False,
                "entryPoint": ["/bin/sh", "-c"],
                "command": [db_cmd],
                "environment": env,
                "secrets": db_secrets,
                "logConfiguration": logcfg("precheck-db"),
            },
            {
                "name": "sign",
                "image": sign_image,
                "essential": True,
                "entryPoint": ["/bin/sh", "-c"],
                "command": [sign_cmd],
                "environment": env,
                "dependsOn": [{"containerName": "db-check", "condition": "COMPLETE"}],
                "logConfiguration": logcfg("precheck-sign"),
            },
        ],
        "tags": [{"key": "Project", "value": "venfit"}, {"key": "Purpose", "value": "precheck"}],
    }
    if has_neo4j:
        with open(neo_script, encoding="utf-8") as f:
            neo_cmd = f.read()
        out["containerDefinitions"].insert(1, {
            "name": "neo4j-check",
            "image": neo_image,
            "essential": False,
            "entryPoint": ["/bin/bash", "-c"],
            "command": [neo_cmd],
            "environment": env,
            "secrets": neo_secrets,
            "logConfiguration": logcfg("precheck-neo4j"),
        })
        out["containerDefinitions"][-1]["dependsOn"].append({"containerName": "neo4j-check", "condition": "COMPLETE"})
    if not db_secrets:
        print("경고: DB_CREDENTIALS 비밀 값이 없다(enable_central_db = false?)", file=sys.stderr)
    json.dump(out, sys.stdout, ensure_ascii=False)


if __name__ == "__main__":
    main()
