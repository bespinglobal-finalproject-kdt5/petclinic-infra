terraform {
  backend "s3" {
    bucket       = "petclinic-prod-tfstate-seoul"
    region       = "ap-northeast-2"
    key          = "petclinic/argocd/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
