# Terraform 실행과 state 관리

GitHub Actions는 PR에서 형식 검사, backend 없는 초기화, 구성 검증, TFLint와 Checkov를 실행한다. CI는 클라우드 자격 증명 없이 동작한다. 실제 `plan`과 `apply`는 배포 권한을 부여받은 담당자가 해당 환경에서 실행한다.

| 작업 폴더 | 공유 state |
|---|---|
| `envs/aws-prod/` | 서울 `ap-northeast-2` · `s3://petclinic-prod-tfstate-seoul/petclinic/aws-prod/terraform.tfstate` (S3 버전 관리·네이티브 잠금) |
| `envs/azure-dr/` | Korea Central · 스토리지 계정 `stpetclinicdrtfstate` · 컨테이너 `tfstate` · Blob `petclinic/azure-dr/terraform.tfstate` (버전 관리·Blob lease 잠금) |

개인·브랜치·모듈별 운영 state는 만들지 않는다. State는 DB 백업이 아니며 비밀 값이 들어갈 수 있다. state, 백업, plan은 Git·PR에 올리지 않는다. `.terraform.lock.hcl`은 provider 버전 기록이므로 커밋한다.

## PROD state와 tfvars를 누가 읽었는지 확인하기

기존 CloudTrail의 `S3 object writes` 선택자는 쓰기만 기록한다. 그래서 누군가 state나 tfvars를 다운로드해도 그 기록에는 나오지 않는다. `module.audit.aws_cloudtrail.s3_write`에 `GetObject` 선택자를 추가해 아래 두 파일의 다운로드도 기록한다.

- `s3://petclinic-prod-tfstate-seoul/petclinic/aws-prod/terraform.tfstate`
- `s3://petclinic-prod-tfstate-seoul/petclinic/aws-prod/config/terraform.tfvars.json`

대상은 `envs/aws-prod/existing-prod.auto.tfvars`의 `terraform_audit_object_arns`에서 정하고 기존 S3 모듈에 전달한다. ARN은 AWS 파일의 전체 주소이며 파일 내용이나 비밀번호가 아니다. `equals`를 사용하므로 버킷 전체, 잠금 파일, bootstrap state는 이번 읽기 기록 범위에 포함하지 않는다. 과거 버전도 같은 객체 경로로 `GetObject`를 요청하면 대상에 포함된다.

다른 환경에서는 `-var-file`로 그 환경의 ARN 목록을 지정한다. `backend.tf`의 설정은 일반 변수처럼 모듈에서 읽을 수 없으므로, backend나 공용 tfvars 경로를 옮길 때 이 목록도 함께 바꿔야 한다. S3에서 내려받는 tfvars에 이 변수를 별도로 넣지 않았다면 기존 PROD의 자동 설정 파일 값이 적용된다.

### 무엇이 바뀌고 언제부터 기록되나?

기존 관리 이벤트와 S3 쓰기 기록은 유지한다. 기존 트레일 `petclinic-prod-s3-write-events`에 읽기 선택자 하나를 추가하며, 기존 이름과 Terraform 관리 주소를 유지한다. 파일을 읽을 IAM 권한을 새로 주거나 state와 tfvars의 내용을 바꾸는 작업은 아니다.

**PR을 병합하는 것만으로 기록이 시작되지는 않는다.** 담당자가 서비스 Terraform의 일반 plan에서 트레일의 선택자 변경을 확인하고 apply한 뒤부터 수집된다. 적용 전에 수집하지 않았던 읽기 기록은 복원되지 않는다. S3 데이터 이벤트 수집 및 로그 저장에는 추가 비용이 발생할 수 있어 두 파일로 범위를 제한한다.

### 담당자는 어디서 확인하나?

1. 적용 후 팀원이 기존 절차로 S3에서 tfvars를 내려받거나 PROD plan을 실행한다. Terraform은 plan 과정에서 state를 읽는다.
2. CloudTrail 로그가 전달된 뒤 감사 로그 읽기 권한이 있는 담당자가 `petclinic-prod-audit-cloudtrail-723926525504` 버킷을 연다.
3. `cloudtrail-data/AWSLogs/723926525504/CloudTrail/ap-northeast-2/` 아래 해당 날짜의 `.json.gz` 파일을 내려받아 압축을 풀고, `eventName = GetObject`와 위 두 파일의 경로를 확인한다. 한 번의 다운로드가 반드시 로그 한 줄과 일치하는 것은 아니다.
4. `eventTime`은 시각, `requestParameters.bucketName/key`는 대상 파일, `userIdentity.arn`은 사용자 또는 역할 세션, `sourceIPAddress`는 접속 IP다. 실패 요청과 구분하려면 `errorCode`도 확인한다.

팀원들이 같은 `petclinic-team-terraform-plan` 역할을 쓰므로 역할 이름만으로는 사람을 구분할 수 없다. 해당 세션을 발급한 `AssumeRole` 관리 이벤트와 연결해 원래 개인 IAM 사용자를 확인한다. 팀원이 적은 세션 이름만으로 신원을 단정하지 않는다. 기본 CloudTrail **이벤트 기록** 화면에는 S3 데이터 이벤트가 표시되지 않으므로 위 로그 파일에서 확인한다.

현재 감사 트레일은 서비스 state에서 관리한다. 서비스 `destroy`로 트레일을 삭제하면 이후 읽기 기록 수집도 중단된다. 감사 버킷은 `force_destroy = false`라 객체가 남아 있으면 버킷 삭제가 실패할 수 있다. 이번 PR은 이 삭제 정책을 바꾸지 않으며, 저장된 로그에는 기존 수명주기 규칙이 적용된다. 재구축 후 트레일이 다시 활성화되면 그 시점부터 수집한다.

[AWS의 S3 데이터 이벤트 설명](https://docs.aws.amazon.com/AmazonS3/latest/userguide/cloudtrail-logging-s3-info.html) · [파일별 이벤트 선택 조건](https://docs.aws.amazon.com/awscloudtrail/latest/userguide/filtering-data-events.html)

## Azure DR backend와 팀 접근

두 실행 루트는 서로의 state를 참조하지 않는다. Azure 스토리지 계정과 컨테이너는 `FINAL`에 Azure DR 워크로드와 별도로 준비하므로 워크로드의 `terraform destroy` 범위에서 제외된다. `FINAL` 리소스 그룹 자체를 삭제하면 저장소도 함께 삭제된다.

- Azure 운영자는 각자 Entra ID로 로그인한다. 관리자는 팀 보안 그룹의 개체 ID를 확인한 뒤 `stpetclinicdrtfstate/blobServices/default/containers/tfstate` 범위에 **Storage Blob Data Contributor**를 부여한다. 이 역할은 state의 읽기·쓰기·삭제와 잠금을 허용한다. 멤버는 그룹에서 관리한다.
- 저장소는 HTTPS·TLS 1.2 이상을 사용하고 익명 Blob 접근과 공유 키 인증을 차단한다. Blob 버전 관리와 Blob·컨테이너 14일 일시 삭제 복구를 사용한다.
- Azure를 처음 배포하는 체크아웃은 `terraform -chdir=infra/envs/azure-dr init`으로 연결한다. 기존 로컬 **Azure** state에 배포한 자원이 있다면 동시 작업을 멈추고 원본 백업과 대상 Blob을 확인한 뒤 해당 체크아웃에서 `init -migrate-state`를 실행한다. 대상에 이미 다른 state가 있으면 덮어쓰기 전에 두 state의 관리 리소스를 대조한다.

팀 그룹에 역할을 부여할 관리자는 `FINAL` 구독을 선택한 뒤 `TEAM_GROUP_ID`에 확인한 Entra 보안 그룹의 개체 ID를 설정하고 아래 명령을 실행한다.

```bash
state_account_id=$(az storage account show -g FINAL -n stpetclinicdrtfstate --query id -o tsv)
az role assignment create --assignee-object-id "${TEAM_GROUP_ID:?Set the Entra security group object ID}" \
  --assignee-principal-type Group --role "Storage Blob Data Contributor" \
  --scope "${state_account_id}/blobServices/default/containers/tfstate"
```

## AWS 관리자: 배포 전 한 번 준비

- 비공개 S3 버킷을 준비하고 퍼블릭 액세스 차단, 기본 암호화, 버전 관리를 확인한다. 이 backend 설정은 버킷을 생성하지 않는다. 버킷 리전은 서비스 리전과 달라도 된다.
- 담당자에게 실제 버킷 이름, 리전, 사용할 AWS 계정과 역할을 전달한다. 액세스 키를 Git이나 채팅에 공유하지 않는다.
- 담당 역할에 해당 prefix의 `s3:ListBucket`, state 객체의 `GetObject`·`PutObject`, 같은 경로의 `.tflock` 객체에 `GetObject`·`PutObject`·`DeleteObject`를 허용한다. 고객 관리 KMS 키를 쓴다면 해당 키 권한도 확인한다. 리소스 배포 권한은 backend 권한과 별개다.

## 기존 체크아웃을 서울에 다시 연결

2026년 11월 26일 운영 state를 오사카에서 서울로 이전했다. 키는 `petclinic/aws-prod/terraform.tfstate`이며 원본의 lineage와 serial을 보존했다. 서울 버킷에는 S3 버전 관리, SSE-S3 암호화, 퍼블릭 액세스 차단과 네이티브 잠금을 사용한다.

서울에는 전환 시점의 최신 state 한 버전부터 보관한다. 오사카 버킷 `petclinic-prod-tfstate-osaka`과 그 안의 과거 state·도쿄 보관본은 폐기 대상이다. 구 버킷을 가리키는 체크아웃에서는 배포를 중단하고 아래 절차로 서울에 연결한다.

배포 역할에 서울 버킷의 state 및 잠금 권한을 부여한다. 기존에 `-backend-config=backend.hcl`을 사용했다면 로컬 override를 [서울 예시](envs/aws-prod/backend.hcl.example)에 맞춘 뒤 연결한다. 아래 명령은 이미 이전된 state에 연결하는 절차다.

```bash
git switch main
git pull --ff-only origin main
cd infra/envs/aws-prod
aws sts get-caller-identity
terraform init -reconfigure -input=false
terraform state list
terraform plan -out=reviewed.tfplan  # 원하는 워크로드 변경이 있을 때만
```

대상과 추가·변경·삭제 내역을 확인한 뒤 **해당 계획만** `terraform apply reviewed.tfplan`으로 적용한다. backend 초기화만으로는 VPC가 생기지 않지만 실제 네트워크 계획을 적용하면 자원이 생성된다. 계획에는 확인한 `aws_account_id`, `aws_region`, `availability_zones`를 입력해야 한다. 로컬 `terraform.tfvars`에 넣을 경우 Git에 올리지 않는다. 같은 환경에 한 번에 하나의 apply만 실행한다. 잠금이 있으면 진행 중인 작업부터 확인하며, state의 직접 편집·삭제 및 임의 잠금 해제는 금지한다. 복구 시 작업을 멈추고 복원할 객체 버전을 팀과 확인한다.

복구가 필요하면 모든 writer를 멈추고 서울의 최신 버전을 먼저 보존한다. 서울 운영 키의 버전 ID와 내용을 확인하고 팀의 승인된 복구 절차를 따른다. 도쿄·오사카 시기의 과거 버전은 서울에서 복원할 수 없다. 보관본을 운영 state에 임의로 덮어쓰지 않는다.

서울 VPC·엣지 모듈 분리 이전의 state를 복원할 때는 커밋 `b6637b4`의 주소 대응표로 기존 AWS 리소스 ID와 현재 모듈 주소를 대조한다.

2026년 11월 26일 오사카 운영 state의 EKS 리소스 26개가 기존 AWS 리소스 ID를 유지한 채 `module.eks`로 이동했다(serial 78 → 79). 옛 루트 주소를 담은 백업을 복원할 때는 배포 전에 해당 버전의 EKS 주소 매핑을 사용해 이전 plan을 확인한다. [EKS 주소 매핑 원본](https://github.com/bespinglobal-finalproject-kdt5/petclinic-infra/blob/d077c40e64b6dd3233f578513db6ba5c8a1054e2/infra/envs/aws-prod/moved.tf)

## 서울 모듈 주소 이전

기존 서울 state를 쓰는 경우 배포 담당자가 모듈 분리 브랜치에서 주소를 한 번 이전한다. 같은 state를 사용하는 팀원의 배포를 멈추고 서울 S3 객체의 현재 버전 ID를 기록한다. `infra/envs/aws-prod`에서 `terraform init`과 `terraform state list`를 실행한 뒤, 표의 기존 주소가 남아 있고 새 주소가 비어 있는 항목에만 `terraform state mv -lock-timeout=60s '기존 주소' '새 주소'`를 실행한다. 앞의 두 행은 모듈 전체를 옮긴다.

| 기존 주소 | 새 주소 |
|---|---|
| `module.edge` | `module.cloudfront` |
| `module.seoul_vpc2.module.management_server` | `module.seoul_vpc2.module.server` |
| `module.seoul_vpc2.module.build_server.aws_security_group.build` | `module.seoul_vpc2.module.server.aws_security_group.build` |
| `module.seoul_vpc2.module.build_server.aws_iam_role.build` | `module.seoul_vpc2.module.server.aws_iam_role.build` |
| `module.seoul_vpc2.module.build_server.aws_iam_role_policy_attachment.ssm` | `module.seoul_vpc2.module.server.aws_iam_role_policy_attachment.build_ssm` |
| `module.seoul_vpc2.module.build_server.aws_iam_instance_profile.build` | `module.seoul_vpc2.module.server.aws_iam_instance_profile.build` |
| `module.seoul_vpc2.module.build_server.aws_instance.build` | `module.seoul_vpc2.module.server.aws_instance.build` |
| `module.seoul_vpc2.module.build_server.aws_eip.build` | `module.seoul_vpc2.module.server.aws_eip.build` |
| `aws_vpc_peering_connection.management_service` | `module.connectivity.aws_vpc_peering_connection.management_service` |
| `aws_vpc_peering_connection_options.management_service` | `module.connectivity.aws_vpc_peering_connection_options.management_service` |
| `aws_vpc_security_group_egress_rule.management_to_rds` | `module.connectivity.aws_vpc_security_group_egress_rule.management_to_rds` |
| `aws_vpc_security_group_ingress_rule.rds_from_management` | `module.connectivity.aws_vpc_security_group_ingress_rule.rds_from_management` |
| `aws_vpc_security_group_ingress_rule.management_api` | `module.connectivity.aws_vpc_security_group_ingress_rule.management_api` |
| `aws_vpc_security_group_ingress_rule.rds_from_eks` | `module.connectivity.aws_vpc_security_group_ingress_rule.rds_from_eks` |
| `aws_vpc_security_group_egress_rule.management_http` | `module.seoul_vpc2.module.server.aws_vpc_security_group_egress_rule.management_http` |
| `aws_vpc_security_group_egress_rule.management_https` | `module.seoul_vpc2.module.server.aws_vpc_security_group_egress_rule.management_https` |

마지막으로 새 주소에 연결된 AWS ID와 전체 `terraform plan`을 확인한다. 이 리팩토링의 기대 결과는 AWS 리소스 생성·변경·삭제 각 0건이다. 팀은 새 모듈 구성이 병합된 `main`에서 배포를 재개한다.

## Azure DR용 NLB 편입

서울 운영 루트의 `module.seoul_vpc1`이 기존 `AWS-Azure` NLB, TCP 5432 리스너, IP 대상 그룹, 주 RDS 타깃 등록, NLB 보안 그룹, NLB 수신·송신 규칙 및 RDS의 NLB 수신 규칙을 관리한다. [리소스 주소와 연결](envs/aws-prod/seoul-vpc1-service/azure-dr-nlb.tf)

편입 전 state를 복구한다면 ELBv2의 리스너·대상 그룹 ARN과 현재 정상 타깃, EC2의 보안 그룹·규칙 ID를 다시 조회한다. 타깃 등록의 import ID는 `<대상 그룹 ARN>,<사설 IP>,5432,<AZ>`다. 기존 객체를 가리키는 8개 주소의 import 계획에서 생성·변경·삭제 건수를 확인한다.
