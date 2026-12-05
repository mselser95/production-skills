locals {
  queues = {
    for name, q in var.queues : name => merge(q, {
      queue_name = q.fifo ? "${name}.fifo" : name
      dlq_name   = q.fifo ? "${name}-dlq.fifo" : "${name}-dlq"
      kms        = q.sse.mode == "kms"
    })
  }

  # (queue, role) pairs, keyed by "<queue>|<role arn>"; role name = last ARN path segment.
  producer_roles = merge([for name, q in local.queues : {
    for arn in q.producers : "${name}|${arn}" => { queue = name, role = element(split("/", arn), length(split("/", arn)) - 1) }
  }]...)
  consumer_roles = merge([for name, q in local.queues : {
    for arn in q.consumers : "${name}|${arn}" => { queue = name, role = element(split("/", arn), length(split("/", arn)) - 1) }
  }]...)
}

resource "aws_sqs_queue" "dlq" {
  for_each = local.queues

  name                              = each.value.dlq_name
  fifo_queue                        = each.value.fifo ? true : null
  content_based_deduplication       = each.value.fifo ? each.value.content_based_deduplication : null
  message_retention_seconds         = each.value.dlq_message_retention_seconds
  visibility_timeout_seconds        = each.value.visibility_timeout_seconds
  receive_wait_time_seconds         = each.value.receive_wait_time_seconds
  sqs_managed_sse_enabled           = each.value.kms ? null : true
  kms_master_key_id                 = each.value.kms ? each.value.sse.kms_key_arn : null
  kms_data_key_reuse_period_seconds = each.value.kms ? each.value.sse.data_key_reuse_seconds : null
  tags                              = merge(var.tags, each.value.tags)
}

resource "aws_sqs_queue" "this" {
  for_each = local.queues

  name                              = each.value.queue_name
  fifo_queue                        = each.value.fifo ? true : null
  content_based_deduplication       = each.value.fifo ? each.value.content_based_deduplication : null
  message_retention_seconds         = each.value.message_retention_seconds
  visibility_timeout_seconds        = each.value.visibility_timeout_seconds
  receive_wait_time_seconds         = each.value.receive_wait_time_seconds
  sqs_managed_sse_enabled           = each.value.kms ? null : true
  kms_master_key_id                 = each.value.kms ? each.value.sse.kms_key_arn : null
  kms_data_key_reuse_period_seconds = each.value.kms ? each.value.sse.data_key_reuse_seconds : null
  tags                              = merge(var.tags, each.value.tags)
}

resource "aws_sqs_queue_redrive_policy" "this" {
  for_each = local.queues

  queue_url = aws_sqs_queue.this[each.key].id
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq[each.key].arn
    maxReceiveCount     = each.value.max_receive_count
  })
}

resource "aws_sqs_queue_redrive_allow_policy" "dlq" {
  for_each = local.queues

  queue_url = aws_sqs_queue.dlq[each.key].id
  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.this[each.key].arn]
  })
}

# The only wildcard principal in this module is the TLS DENY. Access is granted to named roles only.
resource "aws_sqs_queue_policy" "this" {
  for_each = local.queues

  queue_url = aws_sqs_queue.this[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "sqs:*"
        Resource  = aws_sqs_queue.this[each.key].arn
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      }],
      length(each.value.producers) == 0 ? [] : [{
        Sid       = "AllowProducers"
        Effect    = "Allow"
        Principal = { AWS = each.value.producers }
        Action    = ["sqs:SendMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"]
        Resource  = aws_sqs_queue.this[each.key].arn
      }],
      length(each.value.consumers) == 0 ? [] : [{
        Sid       = "AllowConsumers"
        Effect    = "Allow"
        Principal = { AWS = each.value.consumers }
        Action    = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"]
        Resource  = aws_sqs_queue.this[each.key].arn
      }],
    )
  })
}

resource "aws_sqs_queue_policy" "dlq" {
  for_each = local.queues

  queue_url = aws_sqs_queue.dlq[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "sqs:*"
      Resource  = aws_sqs_queue.dlq[each.key].arn
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

# Identity policies per role kind, attached to the roles named in the contract.
resource "aws_iam_policy" "producer" {
  for_each = { for k, q in local.queues : k => q if length(q.producers) > 0 }

  name = "sqs-${each.key}-producer"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{
        Effect   = "Allow"
        Action   = ["sqs:SendMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"]
        Resource = aws_sqs_queue.this[each.key].arn
      }],
      each.value.kms ? [{
        Effect   = "Allow"
        Action   = ["kms:GenerateDataKey", "kms:Decrypt"]
        Resource = each.value.sse.kms_key_arn
      }] : [],
    )
  })
  tags = merge(var.tags, each.value.tags)
}

resource "aws_iam_policy" "consumer" {
  for_each = { for k, q in local.queues : k => q if length(q.consumers) > 0 }

  name = "sqs-${each.key}-consumer"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [{
        Effect   = "Allow"
        Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"]
        Resource = aws_sqs_queue.this[each.key].arn
      }],
      each.value.kms ? [{
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = each.value.sse.kms_key_arn
      }] : [],
    )
  })
  tags = merge(var.tags, each.value.tags)
}

resource "aws_iam_role_policy_attachment" "producer" {
  for_each = local.producer_roles

  role       = each.value.role
  policy_arn = aws_iam_policy.producer[each.value.queue].arn
}

resource "aws_iam_role_policy_attachment" "consumer" {
  for_each = local.consumer_roles

  role       = each.value.role
  policy_arn = aws_iam_policy.consumer[each.value.queue].arn
}
