# AWS 계정 초기 설정

이 디렉터리를 계정마다 한 번 운영해 S3 state 버킷, GitHub OIDC 공급자, 팀원용 plan 역할을 준비한다. 이후에도 이 구성의 변경은 같은 bootstrap state에서 적용한다. 운영 인프라와 bootstrap은 서로 다른 state 키를 사용한다.

### 새 계정

1. 대상 계정의 관리자 자격 증명으로 이 디렉터리에서 시작한다. 아래 예시의 계정 ID와 버킷 이름을 바꿔 로컬 `terraform.tfvars`에 저장한다. `static_bucket_name`은 실제 워크로드 정적 버킷 이름과 맞춘다.

   ```hcl
   aws_account_id     = "123456789012"
   state_bucket_name  = "petclinic-tfstate-123456789012"
   team_plan_user_arns = ["arn:aws:iam::123456789012:user/example-team-member"]
   environment         = "test"
   static_bucket_name = "petclinic-test-static-123456789012"
   ```

2. `terraform init` 후 `terraform plan -out=bootstrap.tfplan`, `terraform apply bootstrap.tfplan`을 실행한다. 최초에는 로컬 state를 사용한다. 계정에 GitHub OIDC 공급자가 이미 있고 다른 팀이 관리한다면 먼저 소유권을 확인한다. 이 루트에서 관리하기로 한 기존 공급자는 plan 전에 `terraform import aws_iam_openid_connect_provider.github arn:aws:iam::<계정ID>:oidc-provider/token.actions.githubusercontent.com`으로 연결한다.
3. `cp backend_override.tf.example backend_override.tf` 후 `terraform init -migrate-state -backend-config="bucket=실제버킷이름"`으로 bootstrap state를 S3로 이관한다. 다음 checkout에서도 같은 override 파일을 준비하고 같은 버킷으로 `terraform init`한다. 로컬 state와 plan에는 민감한 정보가 들어갈 수 있다.
4. 배포 담당자는 대상 계정의 자격 증명과 state 버킷을 확인한다. 현재 PR 검사는 backend 없이 실행하므로 GitHub Environment에 plan용 값을 등록하는 단계는 생략한다.
5. 워크로드 루트에서 `terraform init -backend-config="bucket=실제버킷이름"`으로 시작한다. CloudFront 배포를 생성한 뒤 ID를 bootstrap의 `distribution_id`에 설정하고 bootstrap을 다시 적용하면 역할에 해당 배포에 한정된 조회 권한이 붙는다.

이 절차가 준비하는 범위는 backend와 AWS 인증이다. 워크로드 자체의 정적 버킷 이름, 기존 도메인 위임 및 운영 WAF import ID도 테스트 계정에 맞춰야 전체 환경을 재구축할 수 있다.

### 현재 서울 PROD에서 변경을 적용할 때

서울 PROD의 기존 bootstrap 자원 13개는 S3 버킷 `petclinic-prod-tfstate-seoul`의 `petclinic/bootstrap/terraform.tfstate`에 등록되어 있다. 새 checkout에서는 `backend_override.tf.example`을 `backend_override.tf`로 복사하고 운영 버킷을 지정해 `terraform init`한 뒤 기존 state로 plan한다. 서비스 자원은 같은 버킷의 `petclinic/aws-prod/terraform.tfstate`에서 따로 관리한다.

### 팀원이 같은 PROD state로 plan을 실행하는 방법

#### 관리자·복제 Secret 추가 시 적용 순서

서비스의 `petclinic/prod/db/admin`·`petclinic/prod/db/azure-replication`을 생성하기 전에, 배포 담당자가 기존 bootstrap 입력과 `petclinic/bootstrap/terraform.tfstate`를 사용해 먼저 bootstrap plan을 검토·적용한다. `policies.tf`의 `ReadWasProxySecretMetadata`는 app·관리자·복제 항목의 `DescribeSecret`·`GetResourcePolicy`만 허용하며, `GetSecretValue`는 추가하지 않는다.

그다음 서비스 state에서 Secret 생성 계획을 검토·적용하고, 팀원용 `petclinic-team-terraform-plan` 역할로 전체 서비스 plan을 다시 실행해 신규 항목의 refresh가 성공하는지 확인한다. 관리자 개인 프로필의 plan 성공은 팀원 역할의 권한 검증을 대신하지 않는다. 기존 항목은 `describe-secret`·`get-resource-policy`로 먼저 점검할 수 있지만, 아직 생성하지 않은 이름은 bootstrap 정책 검토나 IAM 시뮬레이션 후 생성 이후에 실제 조회를 검증한다. 다른 자원의 `AccessDenied`가 남으면 전체 plan 성공으로 보고하지 않는다.


계정 운영자는 bootstrap 입력 `team_plan_user_arns`에 해당 계정에서 승인한 사용자의 ARN을 명시한다. 역할은 `sts:AssumeRole`로 전환한다. 팀원용 역할에는 AWS 관리형 `ViewOnlyAccess`와 [서비스별 조회 정책](policies.tf)이 붙는다. S3에서는 서비스 state를 읽고 그 state의 `.tflock` 파일에 한해 쓰고 지울 수 있다. state 읽기는 그 안의 민감한 값에도 접근을 허용한다. 팀원 개인에게 이미 부여된 관리자 권한은 별도로 관리한다.

팀원은 자신의 AWS CLI 설정에 다음 프로필을 추가한다. `source_profile`에 개인 PROD 로그인 프로필 이름을 넣는다.

```ini
[profile petclinic-prod-plan]
source_profile = my-prod-login
role_arn = arn:aws:iam::723926525504:role/petclinic-team-terraform-plan
region = ap-northeast-2
```

저장소 루트에서 아래 첫 명령으로 계정 번호와 팀원용 역할을 확인한다. 배포 담당자가 S3에 올린 실제 PROD 입력값을 내려받아 plan을 실행한다.

```sh
export AWS_PROFILE=petclinic-prod-plan
aws sts get-caller-identity --query '[Account,Arn]' --output text
terraform -chdir=infra/envs/aws-prod init
umask 077
aws s3 cp s3://petclinic-prod-tfstate-seoul/petclinic/aws-prod/config/terraform.tfvars.json infra/envs/aws-prod/terraform.tfvars.json
terraform -chdir=infra/envs/aws-prod plan -input=false -lock-timeout=2m -var-file=terraform.tfvars.json
```

AWS CLI 로그인은 성공하지만 Terraform 1.12에서 자격 증명을 찾지 못하면 다음 CLI 중계 프로필을 추가하고 `AWS_PROFILE=petclinic-prod-plan-tf`를 사용한다. AWS CLI가 같은 팀원용 역할의 임시 자격 증명을 Terraform에 전달한다.

```ini
[profile petclinic-prod-plan-tf]
region = ap-northeast-2
credential_process = aws configure export-credentials --profile petclinic-prod-plan --format process
```

### 기존 bootstrap 자원을 처음 등록할 때

운영 버킷이 이미 있으므로 처음부터 S3 backend를 쓴다. 같은 디렉터리에서 `terraform.tfvars`에 운영 계정 ID, `state_bucket_name = "petclinic-prod-tfstate-seoul"`, `distribution_id = "E2S61J2S8GRLW5"`를 지정한다.

```sh
cp backend_override.tf.example backend_override.tf
cp adopt.tf.example adopt.tf
terraform init -backend-config="bucket=petclinic-prod-tfstate-seoul"
terraform plan -out=bootstrap.tfplan
```

인수 계획은 운영 버킷과 설정 4개, OIDC 공급자 1개, 역할 1개, 권한 연결 1개, 인라인 정책 6개로 총 13개다. 추가·변경·삭제 없이 import만 표시되는지 확인하고 저장한 plan을 적용한다. 팀원용 plan 역할은 워크로드 state를 읽고 해당 잠금 파일만 쓸 수 있다. bootstrap state 변경은 계정 운영자가 수행한다.

### 재구축 후 웹 배포 대상 전달

서비스를 지워도 GitHub OIDC, 팀원용 plan 역할, 웹 배포 역할은 유지한다. 새 계정에서는 해당 계정의 OIDC와 웹 배포 역할을 먼저 준비한다. 웹 역할은 petclinic-app 저장소의 s3-deploy Environment가 발급하는 실제 OIDC subject와 AWS audience만 신뢰하도록 설정한다. 해당 역할 ARN을 그 Environment의 `AWS_WEB_BUILD_IMAGE_S3_ROLE_ARN`에 등록한다. 기존 역할은 현재 신뢰 정책과 관리 위치부터 확인한다.

서비스 tfvars의 `github_web_deploy_role_name`에 위 역할 이름을 지정하면 apply 시 웹 버킷과 CloudFront에 한정된 인라인 정책이 붙는다. 기존 별도 정책은 중복·과다 권한 여부를 검토한다. 서비스 삭제 시 이 정책만 제거되고 역할은 남는다. 빈 입력은 기존 호출 방식과 같다.

서비스 apply 후 현재 웹 배포 대상은 `terraform -chdir=infra/envs/aws-prod output -json web_deploy`로 확인할 수 있다. 여기의 `account_id`, `region`, `bucket`, `distribution_id`가 petclinic-app의 `s3-deploy` Environment 변수 `WEB_DEPLOY_TARGET`과 일치해야 한다. 팀원용 plan 역할은 기존 bootstrap 변수 `distribution_id`를 새 ID로 갱신해 bootstrap에 반영한다.

bootstrap이 새 웹 역할도 관리할 때는 `web_deploy_identity = { name = "petclinic-web-deploy", oidc_subject = "해당 저장소 s3-deploy의 정확한 subject" }`를 설정하고 출력 `web_deploy_role_arn`을 사용한다. 기존 PROD에서 외부 관리 역할을 유지할 때는 이 입력을 비워 둔다. 계정에 GitHub OIDC가 이미 있으면 위의 계정 인수 절차로 중복 생성을 방지한다.

Kubernetes 배포 작업의 계정과 권한은 [EKS 배포용 SSM 설정](../../../docs/kubernetes-ssm.md)을 따른다. 팀원용 plan 역할은 동일한 환경 경로에서 파라미터 값과 태그를 조회한다. 서비스 tfvars와 bootstrap의 `environment`가 같아야 한다.

### PROD 입력 파일 갱신

배포 담당자는 실제 PROD plan으로 검토한 입력 파일을 같은 state 버킷의 `petclinic/aws-prod/config/terraform.tfvars.json`에 업로드한다. 팀원용 역할에는 이 객체의 읽기 권한만 부여한다. 기존 버전은 버킷의 버전 관리에 따라 보존되므로 입력 파일 전체를 민감한 운영 정보로 취급한다.

```sh
aws s3 cp infra/envs/aws-prod/terraform.tfvars.json s3://petclinic-prod-tfstate-seoul/petclinic/aws-prod/config/terraform.tfvars.json --sse AES256
```

업로드하는 파일은 배포 담당자의 실행 환경에 있는 실제 입력이다. S3 객체의 내용은 Terraform 리소스로 관리하지 않는다. 팀원이 내려받은 파일은 저장소의 `*.tfvars.json` 제외 규칙으로 Git에서 제외한다. 기존에 같은 이름의 파일을 Git으로 추적했다면 별도로 정리한다.
