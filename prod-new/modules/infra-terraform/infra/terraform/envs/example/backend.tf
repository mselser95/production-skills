# Backend configuration only: never applied by the gates (they run init -backend=false).
# Native S3 locking (use_lockfile) replaces DynamoDB. No access keys: credentials come from the environment/OIDC.
terraform {
  backend "s3" {
    bucket       = "example-tfstate-123456789012"
    key          = "example/terraform.tfstate"
    region       = "eu-west-1"
    encrypt      = true
    kms_key_id   = "alias/example-tfstate-123456789012"
    use_lockfile = true
  }
}
