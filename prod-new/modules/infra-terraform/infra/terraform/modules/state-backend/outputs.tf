output "bucket_id" {
  description = "State bucket name, for the backend block."
  value       = aws_s3_bucket.state.id
}

output "kms_key_arn" {
  description = "KMS key ARN for the backend `kms_key_id`."
  value       = aws_kms_key.state.arn
}
