output "queue_arns" {
  description = "Queue ARNs by logical name."
  value       = module.sqs.queue_arns
}

output "queue_urls" {
  description = "Queue URLs by logical name."
  value       = module.sqs.queue_urls
}
