output "bucket_id" {
  description = "State bucket for the backend block."
  value       = module.state_backend.bucket_id
}

output "kms_key_arn" {
  description = "State KMS key ARN."
  value       = module.state_backend.kms_key_arn
}
