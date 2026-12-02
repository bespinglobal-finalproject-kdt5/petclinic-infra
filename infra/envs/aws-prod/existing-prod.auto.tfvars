# Non-secret site settings for this existing Seoul PROD root.
# Explicit operator tfvars (-var-file) take precedence.
grafana_private_ip        = "10.20.0.9"
domain                    = "mission-critical.site"
azure_dr_nat_public_ip    = "4.230.9.84"
static_bucket_name        = "petclinic-prod-static"
web_acl_name              = "CreatedByCloudFront-39992858"
web_deploy_role_name      = "web-build-image-s3-cloudfront-role"
final_snapshot_identifier = "petclinic-was-db-poc-final"
