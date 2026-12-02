locals {
  # db.t4g.small 기본 모니터링이 60초마다 AWS/RDS로 넣는다. 전송용 별도 리소스는 없다.
  cloudwatch_metrics = {
    CPUUtilization           = { statistic = "Average", unit = "Percent" }
    FreeableMemory           = { statistic = "Average", unit = "Bytes" }
    CPUCreditBalance         = { statistic = "Average", unit = "Count" }
    ReadIOPS                 = { statistic = "Average", unit = "Count/Second" }
    WriteIOPS                = { statistic = "Average", unit = "Count/Second" }
    DatabaseConnections      = { statistic = "Average", unit = "Count" }
    FreeStorageSpace         = { statistic = "Average", unit = "Bytes" }
    OldestReplicationSlotLag = { statistic = "Maximum", unit = "Bytes" }
  }
}
