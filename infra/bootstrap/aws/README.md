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

### 현재 운영 계정 인수

APP의 배포 역할을 사용하는 운영 계정에서는 `web_deploy_role_arn`에 해당 역할의 전체 ARN을 지정한다. PR Plan 역할에 이 인라인 정책과 배포 대상 SSM 파라미터의 조회 권한이 추가된다.

운영 버킷이 이미 있으므로 처음부터 S3 backend를 쓴다. 같은 디렉터리에서 `terraform.tfvars`에 운영 계정 ID, `state_bucket_name = "petclinic-prod-tfstate-seoul"`, `distribution_id = "E2S61J2S8GRLW5"`를 지정한다.

```sh
cp backend_override.tf.example backend_override.tf
cp adopt.tf.example adopt.tf
terraform init -backend-config="bucket=petclinic-prod-tfstate-seoul"
terraform plan -out=bootstrap.tfplan
```

인수 계획은 운영 버킷과 설정 4개, OIDC 공급자 1개, 역할 1개, 권한 연결 1개, 인라인 정책 6개로 총 13개다. 추가·변경·삭제 없이 import만 표시되는지 확인하고 저장한 plan을 적용한다. PR Plan 역할은 워크로드 state를 읽고 해당 잠금 파일만 쓸 수 있다. bootstrap state 변경은 계정 운영자가 수행한다.
