locals {
  # db.t4g.small 기본 모니터링이 60초마다 AWS/RDS로 넣는다. 전송용 별도 리소스는 없다.
  # Enhanced Monitoring·Performance Insights는 이번 패널에 넣지 않는다. 인스턴스 옵션을 켜야 한다.
  cloudwatch_metrics = {
    CPUUtilization           = { statistic = "Average", unit = "Percent" }      # RDS CPU. Grafana AWS/RDS CPUUtilization Average.
    FreeableMemory           = { statistic = "Average", unit = "Bytes" }        # 사용 가능 메모리. 낮아지면 스왑·OOM 징후.
    CPUCreditBalance         = { statistic = "Average", unit = "Count" }        # t4g 크레딧. 0에 가까우면 CPU 제한.
    ReadIOPS                 = { statistic = "Average", unit = "Count/Second" } # 읽기 IOPS.
    WriteIOPS                = { statistic = "Average", unit = "Count/Second" } # 쓰기 IOPS.
    DatabaseConnections      = { statistic = "Average", unit = "Count" }        # 세션 수. WAS 풀과 맞춰 본다.
    FreeStorageSpace         = { statistic = "Average", unit = "Bytes" }        # 남은 스토리지.
    OldestReplicationSlotLag = { statistic = "Maximum", unit = "Bytes" }        # Azure 논리 복제 슬롯이 밀릴 때. DR 조건 ③ 참고값.
  }

  # Proxy 메트릭도 AWS/RDS에 1분마다 들어온다. 인스턴스 메트릭과 달리 디멘션은 ProxyName이다.
  # 개수 계열은 AWS 문서의 권장 통계가 Sum이다. 빌린 시간만 Average이고 단위는 마이크로초다.
  rds_proxy_cloudwatch_metrics = {
    ClientConnections                         = { statistic = "Sum", unit = "Count" }            # WAS가 Proxy에 연 현재 연결.
    DatabaseConnections                       = { statistic = "Sum", unit = "Count" }            # Proxy가 DB에 연 연결. 유휴 연결을 포함한다.
    MaxDatabaseConnectionsAllowed             = { statistic = "Sum", unit = "Count" }            # max_connections_percent가 정한 상한.
    DatabaseConnectionsBorrowLatency          = { statistic = "Average", unit = "Microseconds" } # 연결을 빌리는 시간. SQL 실행 시간이 아니다.
    DatabaseConnectionsCurrentlyInTransaction = { statistic = "Sum", unit = "Count" }            # 트랜잭션이 열려 있는 DB 연결.
  }
}
