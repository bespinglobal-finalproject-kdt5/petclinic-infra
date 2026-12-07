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
}
