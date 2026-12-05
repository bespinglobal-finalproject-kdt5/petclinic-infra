# 기존 EKS에 Argo CD 설치

이 폴더는 기존 `petclinic-prod-eks` 안에 Argo CD를 설치하는 독립 Terraform 실행 루트다. **새 EKS·VPC·EC2·RDS는 생성하지 않는다.** 기존 AWS 운영 루트에서 이 폴더를 module로 호출하지 않는다.

## 1. 기존 인프라와 분리한 이유

기존 [aws-prod](../aws-prod/)는 AWS 운영 인프라를 관리한다. 이 루트는 AWS 데이터 소스로 기존 EKS의 endpoint·CA를 조회하고, Helm provider로 Argo CD만 관리한다. 기존 서비스 state를 읽거나 복사할 필요는 없다.

Argo CD를 기존 운영 루트와 함께 관리하면 설치 후 릴리스 조회 때문에 서비스 전체 plan에도 private EKS 연결이 필요해진다. 독립 루트로 분리하여 해당 연결 요구를 Argo CD 실행에 한정한다.

저장소에 코드를 push하거나 PR을 병합하는 것과 실제 설치는 별개다. 현재 [GitHub Actions](../../../.github/workflows/terraform-check.yml)는 PR 검사만 수행하며 자동 apply하지 않는다.

## 2. 적용 전 팀 승인

[state 운영 방침](../../STATE.md)은 개인·브랜치·모듈별 운영 state를 금지한다. **Argo CD 전용 공유 state는 독립 배포 단위를 위한 승인 전 예외 제안**이다. 팀에서 경로·담당자·권한을 승인하기 전에는 운영 backend 초기화·plan·apply를 하지 않는다.

- 기존 AWS 서비스 state: `petclinic/aws-prod/terraform.tfstate` — 그대로 유지한다.
- 제안한 Argo CD state: `petclinic/argocd/terraform.tfstate` — 같은 서울 S3 버킷의 별도 객체를 사용한다.
- 버킷: `petclinic-prod-tfstate-seoul`, 리전: `ap-northeast-2`.
- 기존 서비스 state·`.terraform`·운영 tfvars·저장된 plan을 이 폴더로 복사하지 않는다.
- 별도 루트로 분리하기 전에 만든 `argocd.tfplan`은 재사용하지 않는다.

**이 절차는 Argo CD를 아직 설치하지 않은 경우를 전제로 한다.** 기존 서비스 state에 `helm_release.argocd`가 이미 등록되어 있거나, 다른 도구로 설치된 Argo CD가 있으면 중단한다. 파일 이동만으로 state가 이동되지는 않으므로 담당자와 소유권 이전 절차를 별도로 검토한다. state 직접 편집·삭제·덮어쓰기·임의 잠금 해제는 하지 않는다.

## 3. 파일별 역할과 대상

- [providers.tf](./providers.tf): AWS provider, 기존 EKS 조회, Helm provider의 연결·인증.
- [variables.tf](./variables.tf): 계정·리전·클러스터 이름·차트 버전.
- [argocd.tf](./argocd.tf): `helm_release.argocd` 설치 정의.
- [argocd-values.yaml](./argocd-values.yaml): ClusterIP 서비스, Ingress 비활성화.
- [backend.tf](./backend.tf): S3 backend 사용 선언. 실제 연결값은 init 때 전달한다.
- [backend.hcl.example](./backend.hcl.example): 팀이 검토할 전용 backend 예시.
- [.terraform.lock.hcl](./.terraform.lock.hcl): provider 버전과 체크섬 기록. Git에 포함한다.

기본 대상은 계정 `723926525504`, 리전 `ap-northeast-2`, EKS `petclinic-prod-eks`, 차트 `argo-cd` 버전 `10.20.4`다. 실행 전에 실제 코드와 대상이 맞는지 확인한다. 기존 Grafana 비밀번호나 전체 서비스 운영 입력 파일은 이 루트에 필요하지 않다.

## 4. 로컬에서 가능한 코드 검사

Terraform 1.12.2가 있는 환경에서 저장소 루트 기준으로 실행한다. 아래는 backend에 연결하지 않는 검사이며 EKS 설치를 수행하지 않는다. 이미 다른 backend로 초기화한 폴더에서는 `-backend=false`만으로 기존 연결 정보가 지워진다고 가정하지 말고, 별도의 깨끗한 체크아웃에서 검사한다.

```bash
cd infra/envs/argocd
terraform init -backend=false -input=false -lockfile=readonly
terraform fmt -check
terraform validate
```

검증 성공은 구성의 유효성을 뜻하며, EKS 접근·권한·차트 설치 성공을 보장하지 않는다.

## 5. 설치 담당자와 실행 환경

기존 인프라 담당자는 기존 `aws-prod` 실행 방식을 유지한다. 팀은 Argo CD 설치·운영 담당자를 별도로 지정하고, 그 담당자가 아래 조건을 확인한 환경에서 이 루트만 실행한다.

1. Terraform **1.12.2**, AWS CLI, Git, 접속 확인용 kubectl이 준비되어 있어야 한다. Terraform Helm provider를 사용하므로 Helm CLI 설치는 필수가 아니다.
2. 실행 환경에서 private EKS API의 DNS와 TCP 443 연결이 가능해야 한다. 관리 EC2는 후보지만, 일반 WSL·GitHub-hosted Runner에 자동으로 같은 접속 경로가 생기지는 않는다. EKS 공개 endpoint를 임의로 활성화하지 않는다.
3. 실행 신원에 `eks:DescribeCluster`와 차트 설치·조회를 위한 Kubernetes 권한이 있어야 한다. AWS API 조회 성공과 Kubernetes 권한은 별개다.
4. 전용 backend prefix의 `s3:ListBucket`, state 객체의 `s3:GetObject`·`s3:PutObject`, `.tflock` 객체의 `s3:GetObject`·`s3:PutObject`·`s3:DeleteObject` 권한이 필요하다. 기존 관리 EC2 Role에 이 권한이 있다고 가정하지 않는다.
5. Terraform 실행 환경에서 provider·차트 저장소에, EKS 노드에서 컨테이너 이미지 레지스트리에 접근할 수 있어야 한다.

실행 Role과 차트 설치 권한은 **쿠버네티스 관리자와 의논해야 합니다.** 이 루트는 IAM·EKS 접근 항목·보안 그룹을 변경하거나 권한을 추가하지 않는다.

## 6. 승인 후 설치 순서

### 6-1. 코드와 실행 신원 확인

인프라 담당자가 기존 EKS의 준비 상태를 확인한 뒤, 설치 담당자는 승인된 코드 버전을 실행 환경에 준비한다. SSM 세션의 시작 폴더가 아니라 **해당 환경의 저장소 체크아웃 안에 있는 `infra/envs/argocd`**로 이동한다. WSL과 관리 EC2의 체크아웃 경로가 같다고 가정하지 않는다.

```bash
pwd
git rev-parse HEAD
terraform version
aws sts get-caller-identity
aws eks update-kubeconfig --region ap-northeast-2 --name petclinic-prod-eks
kubectl config current-context
kubectl get nodes --request-timeout=10s
```

계정이 `723926525504`이고 context가 대상 클러스터인지 확인한다. `update-kubeconfig`는 실행 환경의 접속 설정을 갱신한다. timeout·Unauthorized·Forbidden이면 설치하지 않는다.

다음은 설치 권한의 일부 확인이며 전체 차트 권한 검사를 대체하지 않는다.

```bash
kubectl auth can-i create namespaces
kubectl auth can-i create customresourcedefinitions.apiextensions.k8s.io
kubectl auth can-i create clusterroles.rbac.authorization.k8s.io
kubectl get pods,deployments,services,secrets -n argocd
```

마지막 명령은 Secret의 값이 아니라 목록을 조회한다. 기존 namespace·리소스가 있다면 설치 이력과 Helm 릴리스 소유권을 담당자가 확인한다. 리소스가 없다는 응답만으로 서비스 state에 과거 등록도 없다고 단정하지 않는다.

### 6-2. 전용 backend 연결

**팀 승인과 권한 확인 후에만** 예시를 로컬 파일로 복사한다. 기존 `backend.hcl`이 있다면 덮어쓰지 말고 내용을 먼저 확인한다.

```bash
cp -i backend.hcl.example backend.hcl
```

`backend.hcl`의 key가 승인된 `petclinic/argocd/terraform.tfstate`인지 확인한다. 기존 `petclinic/aws-prod/terraform.tfstate`를 넣으면 안 된다. 새 체크아웃에서 다음을 실행한다. backend 이전을 요구하는 질문이 나타나면 중단하고 기존 초기화 정보를 확인한다.

```bash
terraform init -backend-config=backend.hcl -input=false -lockfile=readonly
terraform workspace show
terraform fmt -check
terraform validate
```

workspace는 `default`를 사용한다. 개인별 workspace나 임의 backend override를 사용하지 않는다. 이 backend 설정은 S3 버킷 자체를 생성하지 않는다.

### 6-3. 새 계획 검토

```bash
terraform plan -input=false -lock-timeout=2m -out=argocd.tfplan
```

최초 설치의 예상 변경은 `helm_release.argocd` **1 to add, 0 to change, 0 to destroy**다. `data.aws_eks_cluster.target`은 기존 EKS 조회 항목이며 새 클러스터 생성이 아니다. 예상 외 리소스·수정·삭제가 있으면 적용하지 않는다.

plan·state에는 민감정보가 포함될 수 있다. Git·PR·채팅에 파일이나 비밀값을 올리지 않는다. `-lock=false`로 잠금을 우회하지 않는다.

### 6-4. 검토한 계획으로 설치

**담당자가 계획을 검토하고 적용 승인을 받은 뒤에만**, 같은 실행 환경에서 실행한다. 저장된 plan 적용은 별도 확인 질문 없이 시작될 수 있다.

```bash
terraform apply argocd.tfplan
kubectl get pods,svc -n argocd
kubectl wait --for=condition=Available deployment --all -n argocd --timeout=300s
```

이 단계부터 실제 EKS 리소스가 생성된다. timeout·설치 실패 시 자동 정리가 보장되지 않으므로 원인을 확인하기 전에 리소스나 state를 임의로 지우지 않는다.

## 7. 설치 후 별도 작업과 복구

- 현재 설정은 ClusterIP·Ingress 비활성화로, Argo CD용 외부 LB를 생성하지 않는다.
- 화면 접속, Git 인증, Application 등록은 별도 단계다. 현재 코드는 애플리케이션을 자동 등록하지 않는다.
- 기존 Kubernetes 배포 CD와 Argo CD가 같은 리소스를 동시에 변경하지 않도록 담당자와 전환 범위를 합의한다.
- 이후 Argo CD 루트의 plan·apply에도 private EKS 접근이 필요하다. 기존 `aws-prod`는 Argo CD 조회를 위해 이 루트를 실행하지 않는다.
- EKS와 Argo CD가 서로 다른 state이므로 자동 삭제·복구 순서는 연결되지 않는다. EKS 삭제 전에 Argo CD 처리 순서를 검토하고, 재구축 후 접근·state·릴리스 상태를 확인하여 새 계획을 검토한다.
- 이 루트의 destroy는 Argo CD 제거 작업이며 EKS 자체를 삭제하지 않는다. 단, Application finalizer·prune 등으로 인한 하위 앱 영향은 구성에 따라 달라지므로 무영향이라고 가정하지 않는다. 이 문서는 destroy 실행을 승인하는 절차가 아니다.

## 공식 참고 자료

- [Terraform EKS 데이터 소스](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/eks_cluster)
- [Terraform Helm provider](https://registry.terraform.io/providers/hashicorp/helm/latest/docs)
- [S3 backend와 잠금 권한](https://developer.hashicorp.com/terraform/language/backend/s3)
- [EKS private API 접근](https://docs.aws.amazon.com/eks/latest/userguide/cluster-endpoint.html)
