output "queue_arns" {
  description = "Queue ARN by logical queue name."
  value       = { for k, q in aws_sqs_queue.this : k => q.arn }
}

output "queue_urls" {
  description = "Queue URL by logical queue name."
  value       = { for k, q in aws_sqs_queue.this : k => q.url }
}

output "dlq_arns" {
  description = "Dead-letter queue ARN by logical queue name."
  value       = { for k, q in aws_sqs_queue.dlq : k => q.arn }
}

output "producer_policy_arns" {
  description = "Managed producer policy ARN by logical queue name (only queues with producers)."
  value       = { for k, p in aws_iam_policy.producer : k => p.arn }
}

output "consumer_policy_arns" {
  description = "Managed consumer policy ARN by logical queue name (only queues with consumers)."
  value       = { for k, p in aws_iam_policy.consumer : k => p.arn }
}
