# AWS 계정 초기 설정

이 디렉터리를 계정마다 한 번 운영해 S3 state 버킷, GitHub OIDC 공급자, PR Plan 역할을 준비한다. 이후에도 이 구성의 변경은 같은 bootstrap state에서 적용한다. 운영 인프라와 bootstrap은 서로 다른 state 키를 사용한다.

### 새 계정

1. 대상 계정의 관리자 자격 증명으로 이 디렉터리에서 시작한다. 아래 예시의 계정 ID와 버킷 이름을 바꿔 로컬 `terraform.tfvars`에 저장한다. `static_bucket_name`은 실제 워크로드 정적 버킷 이름과 맞춘다.

   ```hcl
   aws_account_id     = "123456789012"
   state_bucket_name  = "petclinic-tfstate-123456789012"
   environment        = "test"
   static_bucket_name = "petclinic-test-static-123456789012"
   ```

2. `terraform init` 후 `terraform plan -out=bootstrap.tfplan`, `terraform apply bootstrap.tfplan`을 실행한다. 최초에는 로컬 state를 사용한다. 계정에 GitHub OIDC 공급자가 이미 있고 다른 팀이 관리한다면 먼저 소유권을 확인한다. 이 루트에서 관리하기로 한 기존 공급자는 plan 전에 `terraform import aws_iam_openid_connect_provider.github arn:aws:iam::<계정ID>:oidc-provider/token.actions.githubusercontent.com`으로 연결한다.
3. `cp backend_override.tf.example backend_override.tf` 후 `terraform init -migrate-state -backend-config="bucket=실제버킷이름"`으로 bootstrap state를 S3로 이관한다. 다음 checkout에서도 같은 override 파일을 준비하고 같은 버킷으로 `terraform init`한다. 로컬 state와 plan에는 민감한 정보가 들어갈 수 있다.
4. 사용하려는 GitHub Environment에서 `AWS_ROLE_TO_ASSUME`와 `AWS_TF_STATE_BUCKET`을 각각 동명의 의미를 갖는 Terraform 출력 `aws_role_to_assume`, `aws_tf_state_bucket` 값으로 설정한다. 현재 워크플로와 역할의 신뢰 정책은 이 저장소의 `terraform-plan` Environment에 고정돼 있다. 테스트 계정을 운영과 동시에 연결하려면 테스트 전용 Environment, 이를 선택하는 workflow, 해당 역할의 정확한 OIDC subject를 함께 구성한다. 운영 Environment 변수를 테스트 값으로 덮어쓰면 운영 PR Plan도 테스트 계정을 보게 된다.
5. 워크로드 루트에서 `terraform init -backend-config="bucket=실제버킷이름"`으로 시작한다. CloudFront 배포를 생성한 뒤 ID를 bootstrap의 `distribution_id`에 설정하고 bootstrap을 다시 적용하면 역할에 해당 배포에 한정된 조회 권한이 붙는다.

이 절차가 준비하는 범위는 backend와 AWS 인증이다. 워크로드 자체의 정적 버킷 이름, 기존 도메인 위임 및 운영 WAF import ID도 테스트 계정에 맞춰야 전체 환경을 재구축할 수 있다.

### 현재 서울 PROD에서 변경을 적용할 때

서울 PROD의 기존 bootstrap 자원 13개는 S3 버킷 `petclinic-prod-tfstate-seoul`의 `petclinic/bootstrap/terraform.tfstate`에 등록되어 있다. 새 checkout에서는 `backend_override.tf.example`을 `backend_override.tf`로 복사하고 운영 버킷을 지정해 `terraform init`한 뒤 기존 state로 plan한다. 서비스 자원은 같은 버킷의 `petclinic/aws-prod/terraform.tfstate`에서 따로 관리한다.

### 기존 bootstrap 자원을 처음 등록할 때

운영 버킷이 이미 있으므로 처음부터 S3 backend를 쓴다. 같은 디렉터리에서 `terraform.tfvars`에 운영 계정 ID, `state_bucket_name = "petclinic-prod-tfstate-seoul"`, `distribution_id = "E2S61J2S8GRLW5"`를 지정한다.

```sh
cp backend_override.tf.example backend_override.tf
cp adopt.tf.example adopt.tf
terraform init -backend-config="bucket=petclinic-prod-tfstate-seoul"
terraform plan -out=bootstrap.tfplan
```

인수 계획은 운영 버킷과 설정 4개, OIDC 공급자 1개, 역할 1개, 권한 연결 1개, 인라인 정책 6개로 총 13개다. 추가·변경·삭제 없이 import만 표시되는지 확인하고 저장한 plan을 적용한다. PR Plan 역할은 워크로드 state를 읽고 해당 잠금 파일만 쓸 수 있다. bootstrap state 변경은 계정 운영자가 수행한다.

### 재구축 후 웹 배포 대상 전달

서비스를 지워도 GitHub OIDC, PR plan 역할, 웹 배포 역할은 유지한다. 새 계정에서는 해당 계정의 OIDC와 웹 배포 역할을 먼저 준비한다. 웹 역할은 petclinic-app 저장소의 s3-deploy Environment가 발급하는 실제 OIDC subject와 AWS audience만 신뢰하도록 설정한다. 해당 역할 ARN을 그 Environment의 `AWS_WEB_BUILD_IMAGE_S3_ROLE_ARN`에 등록한다. 기존 역할은 현재 신뢰 정책과 관리 위치부터 확인한다.

서비스 tfvars의 `github_web_deploy_role_name`에 위 역할 이름을 지정하면 apply 시 웹 버킷과 CloudFront에 한정된 인라인 정책이 붙는다. 기존 별도 정책은 중복·과다 권한 여부를 검토한다. 서비스 삭제 시 이 정책만 제거되고 역할은 남는다. 빈 입력은 기존 호출 방식과 같다.

서비스 apply 후 같은 계정의 AWS 인증과 서비스 backend가 연결된 checkout에서 `scripts/publish-web-target.sh bespinglobal-finalproject-kdt5/petclinic-app`을 실행한다. 실행 주체에는 해당 GitHub Environment 변수 쓰기 권한이 필요하다. 대상 네 값을 한 번에 게시하며 GitHub에 state 전체를 전달하지 않는다. PR plan 역할은 기존 bootstrap 변수 `distribution_id`를 새 ID로 갱신해 bootstrap에 반영한다.

새 고객사에서는 `plan_oidc_subject`를 해당 INFRA 저장소의 정확한 subject로 지정한다. bootstrap이 새 웹 역할도 관리할 때는 `web_deploy_identity = { name = "petclinic-web-deploy", oidc_subject = "해당 저장소 s3-deploy의 정확한 subject" }`를 설정하고 출력 `web_deploy_role_arn`을 사용한다. 기존 PROD에서 외부 관리 역할을 유지할 때는 이 입력을 비워 둔다. 계정에 GitHub OIDC가 이미 있으면 위의 계정 인수 절차로 중복 생성을 방지한다.

Kubernetes 배포 작업의 계정과 권한은 [EKS 배포용 SSM 설정](../../../docs/kubernetes-ssm.md)을 따른다. PR plan 역할은 동일한 환경 경로에서 파라미터 값과 태그를 조회한다. 서비스 tfvars와 bootstrap의 `environment`가 같아야 한다.
