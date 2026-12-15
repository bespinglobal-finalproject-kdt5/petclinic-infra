# EKS 배포 담당자에게 전달할 SSM 설정

서비스 Terraform을 적용하면 서울 PROD의 `/petclinic/prod/kubernetes` 아래에 파라미터 17개가 생긴다. 다른 환경은 서비스와 bootstrap의 `environment`를 같은 값으로 설정한다. 계정과 리전은 배포 작업이 로그인할 때 선택한다. 아래 이름은 경로 뒤에 붙인다.

| 이름 | 형식 | Kubernetes 배포에서 사용하는 곳 |
| --- | --- | --- |
| `aws/account-id`, `aws/region` | String 각각 | 대상 계정과 리전 대조 |
| `eks/cluster-name`, `network/vpc-id` | String 각각 | 클러스터 선택, 로드밸런서 컨트롤러 설정 |
| `gateway/subnet-ids` | StringList | 쉼표로 나눠 내부 ALB의 서브넷 목록으로 전달 |
| `gateway/prefix-list-id`, `gateway/certificate-arn` | String 각각 | CloudFront에서 오는 트래픽의 prefix list, HTTPS 리스너 인증서 |
| `controllers/lbc-role-arn`, `controllers/ca-role-arn` | String 각각 | AWS Load Balancer Controller와 Cluster Autoscaler 서비스 계정 |
| `management/instance-id` | String | 원격 명령을 보낼 때 사용할 관리 EC2의 현재 ID |
| `gateway/access-log-bucket` | String | ALB 로그 버킷. 재구축 시 Gateway 매니페스트의 버킷과 대조 |
| `db/host` | String | RDS 인스턴스 주소. WAS의 Proxy 주소와 구분 |
| `db/port`, `db/name` | String 각각 | JDBC 연결 포트와 데이터베이스 이름 |
| `db/proxy-host`, `db/proxy-user` | String 각각 | WAS용 RDS Proxy 주소와 전용 계정 확인 |
| `workloads/was-role-arn` | String | `was-proxy-iam` 서비스 계정에 연결할 IAM 역할 |

[Terraform이 기록하는 전체 목록](../infra/envs/aws-prod/kubernetes-parameters.tf)과 [Kubernetes 동기화 스크립트](https://github.com/bespinglobal-finalproject-kdt5/kubernetes/blob/c365e50418400a972ae71f7a078d0ebfbd95125f/scripts/sync-infra-and-apply.sh)가 직접 읽는 항목은 다르다. 예를 들어 `gateway/access-log-bucket`은 스크립트의 조회 목록에 없으므로 [Gateway 설정](https://github.com/bespinglobal-finalproject-kdt5/kubernetes/blob/c365e50418400a972ae71f7a078d0ebfbd95125f/networking/internal/gateway.yaml)과 별도로 대조한다.

### 설정 순서

1. 서비스 Terraform을 실행하는 담당자는 해당 환경의 SSM 파라미터와 태그를 조회할 수 있어야 한다. 기존 값 조회에는 같은 리전의 `ssm:DescribeParameters`와 해당 환경 경로의 조회 권한이 필요하다. 서비스 apply에는 해당 경로의 파라미터 생성·갱신·삭제 권한도 필요하다.
2. Kubernetes 배포 작업의 기존 IAM 역할 이름을 서비스 tfvars의 `kubernetes_deploy_reader_role_name`에 지정한다. 역할 이름이 비어 있어도 파라미터는 생성된다. 배포 역할이 이미 해당 경로의 읽기 권한을 받는 환경에서는 별도 정책을 생략할 수 있다.
   관리 EC2에 명령을 보내는 방식이면 GitHub Actions가 이 역할로 먼저 `management/instance-id`를 읽는다. 명령이 시작된 뒤에는 관리 EC2가 자기 역할로 환경 경로를 조회한다. 원격 명령 실행에는 배포 역할의 별도 Run Command 권한이 필요하다.
3. 서비스 기반 apply 성공 후 Kubernetes 배포 작업의 자격 증명으로 아래 명령을 실행한다. AWS CLI의 기본 페이지네이션을 사용한다. 설정을 바꾸는 apply와 조회·배포를 동시에 실행하지 않는다. Terraform이 관리하는 17개가 모두 있고 대상 계정·클러스터가 맞는지 확인한 뒤 Kubernetes 담당자의 배포 코드를 실행한다.
4. EKS의 WAS는 IAM 토큰과 TLS로 Proxy에 연결하고, Proxy가 Secrets Manager에서 앱 계정의 비밀번호를 읽는다. 정적 웹을 배포하는 petclinic-app의 GitHub Actions는 s3-deploy Environment의 `WEB_DEPLOY_TARGET`을 계속 읽는다. 이 SSM 경로에는 Kubernetes용 비밀이 아닌 배포 값만 둔다.

```bash
aws ssm get-parameters-by-path --region ap-northeast-2 \
  --path /petclinic/prod/kubernetes --recursive \
  --query 'Parameters[].[Name,Type,Value]' --output table
```

이 경로에 팀이 먼저 생성한 파라미터가 있으면 기존 관리자를 확인하고 같은 이름을 재사용할 항목을 Terraform에 인수한 뒤 적용한다. 서비스 전체 destroy에는 이 17개도 포함된다. 재구축 시 같은 이름에 새 자원의 값이 기록된다.
