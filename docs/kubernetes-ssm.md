# EKS 배포 담당자에게 전달할 SSM 설정

서비스 Terraform을 적용하면 서울 PROD의 `/petclinic/prod/kubernetes` 아래에 파라미터 13개가 생긴다. 다른 환경은 서비스와 bootstrap의 `environment`를 같은 값으로 설정한다. 계정과 리전은 배포 작업이 로그인할 때 선택한다. 아래 이름은 경로 뒤에 붙인다.

| 이름 | 형식 | Kubernetes 배포에서 사용하는 곳 |
| --- | --- | --- |
| `aws/account-id`, `aws/region` | String 각각 | 대상 계정과 리전 대조 |
| `eks/cluster-name`, `network/vpc-id` | String 각각 | 클러스터 선택, 로드밸런서 컨트롤러 설정 |
| `gateway/subnet-ids` | StringList | 쉼표로 나눠 내부 ALB의 서브넷 목록으로 전달 |
| `gateway/prefix-list-id`, `gateway/certificate-arn` | String 각각 | CloudFront에서 오는 트래픽의 prefix list, HTTPS 리스너 인증서 |
| `controllers/lbc-role-arn`, `controllers/ca-role-arn` | String 각각 | AWS Load Balancer Controller와 Cluster Autoscaler 서비스 계정 |
| `management/instance-id` | String | Kubernetes 배포용 GitHub Actions가 명령을 보낼 관리 EC2의 현재 ID |
| `db/host`, `db/port`, `db/name` | String 각각 | WAS ConfigMap의 PostgreSQL 접속 주소 |

### 설정 순서

1. 기존 bootstrap state를 관리하는 담당자가 plan 역할의 SSM 조회 정책을 반영한다. 이 권한을 먼저 반영해야 다음 인프라 PR의 plan이 기존 파라미터 값과 태그를 읽을 수 있다. Terraform은 메타데이터도 조회하므로 plan 역할에는 같은 리전의 `ssm:DescribeParameters`가 필요하다. 값·태그의 조회 권한은 해당 환경 경로에 한정한다. 서비스 apply를 실행할 주체에는 별도로 이 경로의 파라미터 생성·갱신·삭제 권한이 필요하다.
2. Kubernetes 배포 작업의 기존 IAM 역할 이름을 서비스 tfvars의 `kubernetes_deploy_reader_role_name`에 지정한다. 역할 이름이 비어 있어도 파라미터는 생성된다. 배포 역할이 이미 해당 경로의 읽기 권한을 받는 환경에서는 별도 정책을 생략할 수 있다.
   관리 EC2에 명령을 보내는 방식이면 GitHub Actions가 이 역할로 먼저 `management/instance-id`를 읽는다. 명령이 시작된 뒤에는 관리 EC2가 자기 역할로 환경 경로를 조회한다. 원격 명령 실행에는 배포 역할의 별도 Run Command 권한이 필요하다.
3. 서비스 기반 apply 성공 후 Kubernetes 배포 작업의 자격 증명으로 아래 명령을 실행한다. AWS CLI의 기본 페이지네이션을 사용한다. 설정을 바꾸는 apply와 조회·배포를 동시에 실행하지 않는다. 배포에 필요한 13개가 모두 있고 대상 계정·클러스터가 맞는지 확인한 뒤 Kubernetes 담당자의 배포 코드를 실행한다.
4. DB 사용자명과 비밀번호는 기존 Kubernetes Secret에서 받는다. 정적 웹을 배포하는 petclinic-app의 GitHub Actions는 s3-deploy Environment의 `WEB_DEPLOY_TARGET`을 계속 읽는다. 이 SSM 경로에는 Kubernetes용 비밀이 아닌 배포 값만 둔다.

```bash
aws ssm get-parameters-by-path --region ap-northeast-2 \
  --path /petclinic/prod/kubernetes --recursive \
  --query 'Parameters[].[Name,Type,Value]' --output table
```

이 경로에 팀이 먼저 생성한 파라미터가 있으면 기존 관리자를 확인하고 같은 이름을 재사용할 항목을 Terraform에 인수한 뒤 적용한다. 서비스 전체 destroy에는 이 13개도 포함된다. 재구축 시 같은 이름에 새 자원의 값이 기록된다.
