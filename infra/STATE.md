# Terraform 실행과 state 관리

GitHub Actions는 PR에서 형식 검사, backend 없는 초기화, 구성 검증, TFLint와 Checkov를 실행한다. CI는 클라우드 자격 증명 없이 동작한다. 실제 `plan`과 `apply`는 배포 권한을 부여받은 담당자가 해당 환경에서 실행한다.

| 작업 폴더 | 공유 state |
|---|---|
| `envs/aws-prod/` | 서울 `ap-northeast-2` · `s3://petclinic-prod-tfstate-seoul/petclinic/aws-prod/terraform.tfstate` (S3 버전 관리·네이티브 잠금) |
| `envs/argocd/` | 서울 `ap-northeast-2` · `s3://petclinic-prod-tfstate-seoul/petclinic/argocd/terraform.tfstate` (별도 운영 루트, 기존 릴리스 기록 이전 필요) |
| `envs/azure-dr/` | Korea Central · 스토리지 계정 `stpetclinicdrtfstate` · 컨테이너 `tfstate` · Blob `petclinic/azure-dr/terraform.tfstate` (버전 관리·Blob lease 잠금) |

개인·브랜치·모듈별로 임의의 운영 state를 만들지 않는다. Argo CD는 private EKS 접속이 필요한 별도 운영 실행 단위로 위 전용 key를 사용한다. State는 DB 백업이 아니며 비밀 값이 들어갈 수 있다. state, 백업, plan은 Git·PR에 올리지 않는다. `.terraform.lock.hcl`은 provider 버전 기록이므로 커밋한다.

### Argo CD 독립 실행 루트 — 설치 보존 이전 준비

`envs/argocd`는 기존 EKS를 조회하는 독립 실행 루트다. 기존 설치는 지우지 않고 `module.argocd.helm_release.argocd`를 소스 state에서 관리 해제한 뒤 전용 state의 `helm_release.argocd`로 import한다. 소스의 `removed`는 `destroy = false`다. 코드 수정만으로 이전이 완료되지는 않는다. 두 루트의 writer를 중단하고 백업·대상 state 존재 여부·양쪽 계획을 검토하기 전에는 적용하지 않는다. 기존 서비스 backend와 VPC·EKS·RDS 등 정의는 유지한다. 새 루트는 private EKS에 접근 가능한 환경에서 실행한다. [이전 절차와 중단 조건](envs/argocd/README.md)을 따른다.

## Azure DR backend와 팀 접근

두 실행 루트는 서로의 state를 참조하지 않는다. Azure 스토리지 계정과 컨테이너는 `FINAL`에 Azure DR 워크로드와 별도로 준비하므로 워크로드의 `terraform destroy` 범위에서 제외된다. `FINAL` 리소스 그룹 자체를 삭제하면 저장소도 함께 삭제된다.

- Azure 운영자는 각자 Entra ID로 로그인한다. 관리자는 팀 보안 그룹의 개체 ID를 확인한 뒤 `stpetclinicdrtfstate/blobServices/default/containers/tfstate` 범위에 **Storage Blob Data Contributor**를 부여한다. 이 역할은 state의 읽기·쓰기·삭제와 잠금을 허용한다. 멤버는 그룹에서 관리한다.
- 입력 파일은 같은 계정의 다른 컨테이너 `tfinputs`에 둔다. Blob 이름은 `petclinic/azure-dr/config/terraform.tfvars`이고, 본문은 배포 담당자 로컬의 `envs/azure-dr/terraform.tfvars`다. 팀 그룹에는 그 컨테이너 범위로 **Storage Blob Data Reader**만 준다. 이 컨테이너와 Blob, Reader 할당만 [Azure bootstrap](bootstrap/azure/README.md)이 관리한다. `envs/azure-dr` destroy로 지워지지 않는다. state 계정과 `tfstate` 컨테이너는 이 루트에서도 만들지 않는다.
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

이 절은 `AWS-Azure` NLB를 state로 들이던 때의 기록이다. 7번에서 `envs/aws-prod/seoul-vpc1-service/azure-dr-nlb.tf`를 지웠고, apply로 state의 NLB, 리스너, 타깃 그룹, `petclinic-nlb-pg-sg`, RDS의 NLB 수신 규칙도 삭제했다.

편입 전 state를 복구한다면 ELBv2의 리스너·대상 그룹 ARN과 현재 정상 타깃, EC2의 보안 그룹·규칙 ID를 다시 조회한다. 타깃 등록의 import ID는 `<대상 그룹 ARN>,<사설 IP>,5432,<AZ>`다. 기존 객체를 가리키는 8개 주소의 import 계획에서 생성·변경·삭제 건수를 확인한다.
