# PetClinic DB DR 자동화

현재 실행 안내는 [FOUR_STEPS.md](FOUR_STEPS.md)를 따른다.

- AWS SQL: 로컬 → 기존 Azure VM SSH → 기존 VPN → AWS RDS.
- Azure SQL·Docker: 로컬 → Azure VM Run Command → Azure PostgreSQL.
- AWS 계정 확인·RDS SG 변경: 로컬 AWS CLI.
- RDS·EKS·Proxy SG ID: 같은 AWS 프로필로 현재 공유 서비스 Terraform의 `db_dr_network` 출력 조회. 출력이 state에 반영되어 있어야 하며 준비 절차는 [FOUR_STEPS.md](FOUR_STEPS.md)를 따른다.
- AWS SSM·관리 EC2·kubectl·Kubernetes Secret에 의존하지 않는다.
- 관리자 비밀번호는 숨김 입력으로 받고 SSH 표준입력으로만 전달한다. 기존 AWS Secret을 지정하는 조회 검증도 지원한다.
- 시퀀스 검사·보정, Argo CD·HPA 제어, DNS 전환은 하지 않는다.
- 네 단계의 실행 파일과 공통 모듈을 같은 폴더에 유지한다. 공통 모듈은 직접 실행하지 않는다.
- 서울 RDS/VPN에 접근 가능한 통제 리허설용이다. 리전 광역 장애용 강제 전환 경로는 포함하지 않는다.

## 파일

1. [aws_write_fence.py](aws_write_fence.py)
2. [compare_replication.py](compare_replication.py)
3. [disable_subscription.py](disable_subscription.py)
4. [verify_azure_write.py](verify_azure_write.py)

공통 코드: [_steps.py](_steps.py), [db_dr.py](db_dr.py), [remote.py](remote.py), [_step_remote.py](_step_remote.py).

```bash
python3 -m unittest discover -s scripts/db-dr -p 'test_*.py' -v
```
