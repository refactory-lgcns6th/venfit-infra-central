# 중앙 apply에 필요한 권한 (12/20 사전 점검에서 초안을 뽑음, 옮겨 적기 전)

`scripts/precheck/80_permissions.sh`가 CloudTrail 기록으로 만든 초안(`precheck-results/<환경>/required-permissions.draft.md`)을 읽고 옮긴다.
공개 레포라 계정 ID는 적지 않는다(`<ACCOUNT_ID>`).

| 서비스 | 동작 | 비고 |
|---|---|---|
| (사전 점검 초안을 옮겨 적기 전) | | |

손으로 더할 것: `iam:PassRole`(배치 실행·작업 역할, Lambda 역할, 스케줄러 역할), S3 객체 단위 동작(데이터 이벤트는 기록에 없다).
