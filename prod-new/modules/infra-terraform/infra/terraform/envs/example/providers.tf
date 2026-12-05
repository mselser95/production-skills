# No access keys, ever: credentials come from the OIDC-assumed role in CI (see ci/terraform.yml).
provider "aws" {
  region = var.region

  skip_credentials_validation = var.offline
  skip_requesting_account_id  = var.offline
  skip_metadata_api_check     = var.offline
  skip_region_validation      = var.offline

  default_tags {
    tags = {
      managed-by = "opentofu"
      env        = var.env
    }
  }
}
