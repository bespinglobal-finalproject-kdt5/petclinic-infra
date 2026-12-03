# 서울 PROD 서비스 철거와 재구축

이 경로는 기존 서비스 전체를 철거하기로 결정했을 때만 사용한다. 스크립트는 plan만 저장한다. 정상적인 PR plan과 장애 복구 workflow는 그대로 쓴다. DNS·WAF의 조건부 인수, Kubernetes 담당자의 SSM 조회 배포 코드, 웹 배포 대상 전달 PR을 먼저 병합한다.

## 준비

별도 worktree에 현재 main을 받아 운영 서비스 S3 backend로 초기화한다. 저장한 plan에는 비밀값이 들어갈 수 있어 Git 밖의 개인 디렉터리를 쓴다. 기존 쓰기·배포를 중지하고 도메인 등록처 권한, GitHub 접속 역할, 이미지·비밀값, 보존할 데이터 위치를 기록한다. 이전 진료를 복원할 경우 읽을 수 있는 백업 식별자를 확보한다. 임시 DB 복원 시험은 이 절차에 포함하지 않는다. Azure 쪽 NLB 소비자와 점검 시간을 맞춘다.

```bash
export STATE_BUCKET=petclinic-prod-tfstate-seoul
export AWS_ACCOUNT_ID=723926525504
: "${PROD_TFVARS:?운영 tfvars 절대 경로}"
: "${PLAN_DIR:?Git 밖의 개인 plan 디렉터리}"
terraform -chdir=infra/envs/aws-prod init -backend-config="bucket=$STATE_BUCKET"
```

## 서비스 철거

1. 아래 파일을 **전용 worktree에만** 복사한다. 운영 tfvars의 final_snapshot_identifier에 미사용 이름을 지정한다. prepare plan은 **RDS 삭제 보호 해제, 웹·로그 S3 5개의 내용 삭제 허용, CloudFront 비활성화 및 VPC origin 분리**를 포함한다. ACL·감사 보존 기간이나 S3 Object Lock이 있는 경우 강제 삭제 설정으로 우회할 수 없다. 보존할 데이터는 먼저 옮긴다. 일반 서비스 업데이트를 함께 적용하지 않는다.

```bash
cp ops/service-rebuild/edge_override.tf.example infra/envs/aws-prod/cloudfront/teardown_override.tf
cp ops/service-rebuild/logs_override.tf.example infra/envs/aws-prod/S3/teardown_override.tf
cp ops/service-rebuild/db_override.tf.example infra/envs/aws-prod/seoul-vpc1-service/teardown_override.tf
ops/service-rebuild/plan.sh prepare "$PROD_TFVARS" "$PLAN_DIR/prepare.tfplan"
```

2. 각 단계에서 저장한 plan을 읽고 그 파일을 사용해 별도로 적용한다. 예를 들어 prepare 단계는 `terraform -chdir=infra/envs/aws-prod apply "$PLAN_DIR/prepare.tfplan"`이다. CloudFront 상태가 Deployed이고 VPC origin 분리가 끝났는지 확인한다. EKS 컨트롤러가 살아 있을 때 올바른 kubectl context에서 petclinic 네임스페이스의 HTTPRoute와 Gateway petclinic-internal을 삭제하고 내부 ALB가 AWS에서 사라질 때까지 기다린다. Terraform이 관리하는 AWS-Azure NLB는 서비스 destroy가 처리한다.
3. `ops/service-rebuild/plan.sh destroy "$PROD_TFVARS" "$PLAN_DIR/destroy.tfplan"`으로 실제 삭제 목록을 확인한다. 서비스 RDS·EKS·EC2·DNS·인증서·웹/로그 버킷과 Kubernetes 배포용 SSM 파라미터 12개가 대상이다. S3 state 버킷, GitHub OIDC·plan·웹 배포 역할은 보존한다. 서비스 범위의 IAM 정책은 삭제 대상일 수 있다. 자원이 목록과 다르면 적용 전에 관리 위치를 확인한다. 저장한 destroy plan 적용이 끝나면 서비스 state의 관리 항목이 비었는지 확인한다. 삭제 중 실패하면 원인을 처리하고 남은 state로 다시 plan한다. 과거 state 버전으로 되감지 않는다.

## 빈 서비스 state에서 다시 생성

깨끗한 main worktree에서 같은 서비스 backend를 초기화한다. 기존 자원 인수용 zone/WAF ID와 예전 ALB ARN은 비운다. 스냅샷 복원이 목적이면 운영 tfvars에 restore_snapshot_identifier를 지정한다. 외부 PostgreSQL 덤프를 쓰는 경우 새 DB에 직접 복원하고 WAS 기동 전 자격 증명과 스키마를 맞춘다.

1. `plan.sh dns`로 새 DNS 영역만 계획한다. 위와 같은 tfvars·plan 경로 인자를 준다. 적용 후 `terraform -chdir=infra/envs/aws-prod state show module.cloudfront.aws_route53_zone.delegated`의 name_servers를 등록처에 반영한다. 인증서 DNS 검증이 가능해지기 전에는 전체 기반 apply가 대기할 수 있다. 최초 계정 설치는 이 철거 후 전용 검사와 별개다.
2. `plan.sh foundation`으로 기반을 계획·적용한다. 중간 실패나 재실행 시 같은 backend에서 이 단계부터 다시 plan한다. DB·EKS·ACM·비활성 CloudFront와 웹 버킷을 준비한다. 기반 apply가 성공하면 Kubernetes 배포 역할로 아래 PROD 경로를 조회한다. 다른 환경은 경로와 리전을 해당 환경에 맞춘다. 계정·클러스터를 대조하고 12개 값이 모두 준비된 뒤 Kubernetes 담당자의 SSM 방식으로 WAS·Gateway를 배포한다. WAS의 DB 주소와 내부 ALB의 타깃 상태를 확인한다.

   ```bash
   aws ssm get-parameters-by-path --region ap-northeast-2 --recursive \
     --path /petclinic/prod/kubernetes --query 'Parameters[].Name' --output table
   ```

3. `web_deploy` 출력으로 petclinic-app 저장소의 s3-deploy 환경 변수를 게시하고 해당 웹 버킷에 지정한 릴리스를 배포한다. `plan.sh edge`로 새 ALB 연결과 공개 웹 전달을 계획·적용한다. bootstrap의 CloudFront 조회 권한도 새 배포 ID로 맞춘다.
4. 정상 운영 tfvars에 최종 CloudFront·S3 전달 옵션을 반영하고 일반 plan으로 예상 밖의 차이를 확인한다. 공개 도메인에서 WAS의 신규 진료 등록·재조회, 복원을 선택한 경우 기존 진료 조회, Grafana와 Azure 연동을 확인한다.
