variable "retained" {
  description = "The retained root's rebuild_inputs output, supplied by the operator."
  type = object({
    account_id               = string
    region                   = string
    cluster_name             = string
    service_vpc_id           = string
    app_subnets              = object({ app_1 = string, app_2 = string })
    public_subnets           = list(string)
    management_role          = string
    management_ip            = string
    management_instance      = string
    management_nat_public_ip = string
    rds_security_group_id    = string
    build_subnet             = string
    build_sg                 = string
    build_instance_profile   = string
    build_ami                = string
    certificate_arn          = string
    prefix_list              = string
    db                       = object({ host = string, port = number, name = string })
  })
  validation {
    condition     = var.retained.account_id == var.aws_account_id && var.retained.region == var.aws_region && var.retained.cluster_name == var.cluster_name
    error_message = "Select the matching retained PROD account, region and cluster outputs."
  }
}
