#!/bin/sh
# 사전 점검 배치 컨테이너 3: 배치 보안 그룹에서 중앙 Neo4j(bolt 7687)에 붙어 쓰고 읽고 지운다(neo4j 이미지의 cypher-shell).
# 환경 변수는 수집 배치 작업 정의에서 그대로 가져온다: NEO4J_URI, NEO4J_USER, NEO4J_PASSWORD
# 서버가 막 켜졌거나 첫 부팅(Docker 설치)일 수 있어 최대 6분 30초 기다린다(aws ecs wait가 10분까지만 기다린다). 마지막 줄에 NEO4J_OK 또는 NEO4J_FAIL을 찍는다.
export NEO4J_USERNAME="$NEO4J_USER"
q() { cypher-shell -a "$NEO4J_URI" --format plain "$1"; }
start=$(date +%s)
until q "RETURN 1" >/dev/null 2>/tmp/err; do
  if [ $(($(date +%s) - start)) -ge 390 ]; then tail -3 /tmp/err; echo NEO4J_FAIL; exit 1; fi
  sleep 10
done
echo "접속까지 $(($(date +%s) - start))초"
if q "MERGE (n:Precheck {id: 'synthetic'}) RETURN count(n)" && q "MATCH (n:Precheck) DETACH DELETE n"; then
  echo NEO4J_OK
else
  echo NEO4J_FAIL
  exit 1
fi
