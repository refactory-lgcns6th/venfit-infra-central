# 중앙 apply에 필요한 권한

`scripts/precheck/80_permissions.sh`가 CloudTrail 기록으로 만든 초안(`precheck-results/<환경>/required-permissions.draft.md`)을 옮겼다.
공개 레포라 계정 ID는 적지 않는다(`<ACCOUNT_ID>`).

- 뽑은 날: 2026-12-20 (12/20 사전 점검, `make precheck-permissions`)
- 분석 기간: 2026-12-20 11:04 ~ 11:25 KST (중앙 bootstrap·apply·verify). **지우기(destroy) 전이라 Delete 계열은 들어 있지 않다**
- 주체: 사전 점검용 IAM 사용자
- 원본: `precheck-results/precheck/generated-policy.json`, `required-permissions.draft.md`(커밋하지 않음)
- Access Analyzer 결과는 `isComplete: false`였다. 동작 단위로 뽑지 못하는 서비스는 빠지므로 아래 "손으로 더할 것"을 함께 준다.

## 12/20 실제로 쓴 동작 (Access Analyzer)

| 서비스 | 동작 |
|---|---|
| billing | GetBillingViewData |
| budgets | ListTagsForResource, ModifyBudget, ViewBudget |
| ec2 | AssociateRouteTable, AttachInternetGateway, AuthorizeSecurityGroupEgress, AuthorizeSecurityGroupIngress, CreateInternetGateway, CreateNetworkAclEntry, CreateRoute, CreateRouteTable, CreateSecurityGroup, CreateSubnet, CreateTags, CreateVpc, DeleteNetworkAclEntry, DescribeAvailabilityZones, DescribeInternetGateways, DescribeNetworkAcls, DescribeRouteTables, DescribeSecurityGroupRules, DescribeSecurityGroups, DescribeSubnets, DescribeVpcAttribute, DescribeVpcs, ModifyVpcAttribute, RevokeSecurityGroupEgress, RevokeSecurityGroupIngress |
| ecr | CreateRepository, DescribeRepositories, GetLifecyclePolicy, ListTagsForResource, PutLifecyclePolicy, TagResource |
| ecs | CreateCluster, DeregisterTaskDefinition, DescribeClusters, DescribeTaskDefinition, DescribeTasks, RegisterTaskDefinition, RunTask |
| iam | AttachRolePolicy, CreateRole, CreateServiceLinkedRole, GetRole, GetRolePolicy, ListAttachedRolePolicies, ListRolePolicies, PutRolePolicy |
| kms | CreateAlias, CreateGrant, CreateKey, Decrypt, DescribeKey, Encrypt, GenerateDataKey, GetKeyPolicy, GetKeyRotationStatus, GetPublicKey, ListAliases, ListResourceTags, PutKeyPolicy, TagResource |
| lambda | AddPermission, AssociateRuntimeAlias, CreateFunction, CreateFunctionUrlConfig, GetFunction, GetFunctionCodeSigningConfig, GetFunctionUrlConfig, GetPolicy, ListVersionsByFunction, PassCapacityProvider |
| logs | CreateLogGroup, DescribeLogGroups, DescribeLogStreams, ListTagsForResource, PutRetentionPolicy |
| rds | AddTagsToResource, CreateDBInstance, CreateDBSubnetGroup, CreateTenantDatabase, DescribeDBInstances, DescribeDBSubnetGroups, ListTagsForResource |
| s3 | CreateBucket, GetAccelerateConfiguration, GetBucketAcl, GetBucketCORS, GetBucketLogging, GetBucketObjectLockConfiguration, GetBucketOwnershipControls, GetBucketPolicy, GetBucketPublicAccessBlock, GetBucketRequestPayment, GetBucketTagging, GetBucketVersioning, GetBucketWebsite, GetEncryptionConfiguration, GetLifecycleConfiguration, GetReplicationConfiguration, PutBucketOwnershipControls, PutBucketPublicAccessBlock, PutBucketTagging, PutBucketVersioning, PutEncryptionConfiguration, PutLifecycleConfiguration |
| secretsmanager | CreateSecret, DescribeSecret, GetResourcePolicy, GetSecretValue, PutResourcePolicy, PutSecretValue, TagResource |
| sts | GetCallerIdentity |

`billing`·`budgets`의 조회 동작, `ecs:RunTask`·`DescribeTasks`, `kms:Encrypt`·`GetPublicKey`는 verify(배치 1회 실행, 서명 확인)에서 나왔다. apply만 하는 역할에는 빼도 된다.

## 손으로 더할 것

- `iam:PassRole`: 배치 실행·작업 역할, Lambda 역할, 스케줄러 역할(Access Analyzer 생성 정책에 들어가지 않는다)
- EventBridge Scheduler: `scheduler:CreateSchedule`, `GetSchedule`, `UpdateSchedule`, `DeleteSchedule`(`batch.tf`. 결과에 서비스가 아예 없다)
- Lambda 태그·코드: `lambda:TagResource`, `ListTags`, `UpdateFunctionCode`, `UpdateFunctionConfiguration`, `RemovePermission`
- S3 객체 단위 동작(데이터 이벤트는 기록에 없다)
- Bedrock(작업 지시 v9 PR D, 12/20 사전 점검 뒤 추가): apply는 `iam:PutRolePolicy`(이미 있음)만 쓴다. 대신 **중앙 운영 계정에서 Claude Haiku 5.5 모델 사용 신청**을 사람이 한다(계정마다 따로). 배치 작업 역할은 `bedrock:InvokeModel`·`InvokeModelWithResponseStream`을 Haiku와 GPT-6 Luna는 Global 추론 프로필로만, Titan V2 임베딩은 `InvokeModel`을 서울 리전 안 모델로만 쓴다(`bedrock.tf`)
- 중앙 Neo4j(작업 지시 v10, 12/20 사전 점검 뒤 추가): `ec2:RunInstances`, `DescribeInstances`, `DescribeInstanceAttribute`, `DescribeInstanceTypes`, `DescribeVolumes`, `DescribeImages`, `ModifyInstanceAttribute`, `StartInstances`, `StopInstances`, `TerminateInstances`, `CreateEgressOnlyInternetGateway`, `DescribeEgressOnlyInternetGateways`, `DeleteEgressOnlyInternetGateway`, `AssociateVpcCidrBlock`, `AssignIpv6Addresses`, `iam:CreateInstanceProfile`·`GetInstanceProfile`·`AddRoleToInstanceProfile`·`RemoveRoleFromInstanceProfile`·`DeleteInstanceProfile`, `iam:PassRole`(EC2·스케줄러·DLM 역할), `dlm:CreateLifecyclePolicy`·`GetLifecyclePolicy`·`DeleteLifecyclePolicy`·`TagResource`, `ssm:GetParameter`(공개 AMI 매개변수). 코드로 뽑은 목록이라 다음 사전 점검에서 확인한다
- **지우기용 Delete 계열 전부**: 분석 기간이 destroy 전이라 없다(예: `ec2:DeleteVpc`, `DeleteSubnet`, `DeleteSecurityGroup`, `rds:DeleteDBInstance`, `DeleteDBSubnetGroup`, `s3:DeleteBucket`, `lambda:DeleteFunction`, `DeleteFunctionUrlConfig`, `ecs:DeleteCluster`, `ecr:DeleteRepository`, `kms:ScheduleKeyDeletion`, `DeleteAlias`, `iam:DeleteRole`, `DeleteRolePolicy`, `DetachRolePolicy`, `ListInstanceProfilesForRole`(역할을 지우기 전 조회, 12/22 지우기에서 확인), `logs:DeleteLogGroup`, `secretsmanager:DeleteSecret`, `budgets:DeleteBudget`)
