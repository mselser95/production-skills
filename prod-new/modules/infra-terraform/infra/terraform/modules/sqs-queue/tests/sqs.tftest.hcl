# Provenance: candidate (module behaviour under mock_provider, no credentials); ttl 2027-06-01.
# pinning: false. Rule sources: SQS security best practices (TLS deny, no public principal), DLQ docs
# (DLQ retention >= source, redrive allow by queue). Not tied to a ratified invariant.
mock_provider "aws" {
  # Mocked computed strings are random, not ARN-shaped; the provider validates ARNs, so give them a shape.
  mock_resource "aws_sqs_queue" {
    defaults = {
      arn = "arn:aws:sqs:eu-west-1:123456789012:mock"
      url = "https://sqs.eu-west-1.amazonaws.com/123456789012/mock"
    }
  }
  mock_resource "aws_iam_policy" {
    defaults = { arn = "arn:aws:iam::123456789012:policy/mock" }
  }
}

variables {
  queues = {
    orders = {
      producers = ["arn:aws:iam::123456789012:role/api"]
      consumers = ["arn:aws:iam::123456789012:role/worker"]
    }
    ledger = {
      fifo                        = true
      content_based_deduplication = true
      sse                         = { mode = "kms", kms_key_arn = "arn:aws:kms:eu-west-1:123456789012:key/11111111-2222-3333-4444-555555555555" }
      consumers                   = ["arn:aws:iam::123456789012:role/worker"]
    }
  }
}

run "defaults_are_encrypted_and_named" {
  command = apply

  assert {
    condition     = aws_sqs_queue.this["orders"].sqs_managed_sse_enabled == true && aws_sqs_queue.dlq["orders"].sqs_managed_sse_enabled == true
    error_message = "a queue without kms must use SSE-SQS, DLQ included"
  }
  assert {
    condition     = aws_sqs_queue.this["ledger"].name == "ledger.fifo" && aws_sqs_queue.dlq["ledger"].name == "ledger-dlq.fifo"
    error_message = "FIFO queues and their DLQs carry the .fifo suffix"
  }
  assert {
    condition     = aws_sqs_queue.this["ledger"].kms_master_key_id == "arn:aws:kms:eu-west-1:123456789012:key/11111111-2222-3333-4444-555555555555"
    error_message = "kms mode sets the key"
  }
  assert {
    condition     = aws_sqs_queue.dlq["orders"].message_retention_seconds >= aws_sqs_queue.this["orders"].message_retention_seconds
    error_message = "DLQ retention must be >= source retention"
  }
}

run "queue_policy_denies_plain_http_and_grants_named_roles_only" {
  command = apply

  assert {
    condition     = jsondecode(aws_sqs_queue_policy.this["orders"].policy).Statement[0].Condition.Bool["aws:SecureTransport"] == "false" && jsondecode(aws_sqs_queue_policy.this["orders"].policy).Statement[0].Effect == "Deny"
    error_message = "first statement must deny aws:SecureTransport=false"
  }
  assert {
    condition = alltrue([for s in jsondecode(aws_sqs_queue_policy.this["orders"].policy).Statement :
    s.Effect == "Deny" || s.Principal != "*"])
    error_message = "no Allow statement may use a wildcard principal"
  }
  assert {
    condition     = jsondecode(aws_sqs_queue_policy.dlq["orders"].policy).Statement[0].Effect == "Deny"
    error_message = "DLQ also denies plain HTTP"
  }
}

run "redrive_wiring" {
  command = apply

  assert {
    condition     = jsondecode(aws_sqs_queue_redrive_policy.this["orders"].redrive_policy).maxReceiveCount == 5
    error_message = "default maxReceiveCount is 5"
  }
  assert {
    condition     = jsondecode(aws_sqs_queue_redrive_allow_policy.dlq["orders"].redrive_allow_policy).redrivePermission == "byQueue"
    error_message = "DLQ accepts redrive only from its own source queue"
  }
}

run "roles_get_attached_policies" {
  command = apply

  assert {
    condition     = length(aws_iam_role_policy_attachment.producer) == 1 && length(aws_iam_role_policy_attachment.consumer) == 2 && aws_iam_role_policy_attachment.producer["orders|arn:aws:iam::123456789012:role/api"].role == "api"
    error_message = "one producer attachment (role api) and two consumer attachments"
  }
  assert {
    condition     = length(aws_iam_policy.producer) == 1 && length(aws_iam_policy.consumer) == 2
    error_message = "policies exist only for queues that have such roles"
  }
}

run "kms_mode_without_key_is_refused" {
  command = plan
  variables {
    queues = { q = { sse = { mode = "kms" } } }
  }
  expect_failures = [var.queues]
}

run "unencrypted_mode_does_not_exist" {
  command = plan
  variables {
    queues = { q = { sse = { mode = "none" } } }
  }
  expect_failures = [var.queues]
}

run "dlq_retention_shorter_than_source_is_refused" {
  command = plan
  variables {
    queues = { q = { message_retention_seconds = 600000, dlq_message_retention_seconds = 100000 } }
  }
  expect_failures = [var.queues]
}

run "wildcard_or_user_principal_is_refused" {
  command = plan
  variables {
    queues = { q = { producers = ["*"] } }
  }
  expect_failures = [var.queues]
}

# Contract fixture: same shape broker-sqs generates (sqs/terraform/queues.auto.tfvars.json). The wiring replaces
# tests/fixtures/queues.auto.tfvars.json with the generated file to prove the real contract loads.
run "contract_fixture_loads" {
  command = apply
  variables {
    queues = jsondecode(file("tests/fixtures/queues.auto.tfvars.json")).queues
  }

  assert {
    condition     = length(aws_sqs_queue.this) == length(jsondecode(file("tests/fixtures/queues.auto.tfvars.json")).queues)
    error_message = "every queue of the fixture becomes a queue"
  }
  assert {
    condition     = length(aws_sqs_queue.dlq) == length(aws_sqs_queue.this)
    error_message = "the module builds one DLQ per queue"
  }
}

run "tls_deny_value_on_every_queue_and_dlq_policy" {
  command = apply

  assert {
    condition = alltrue([for k, p in aws_sqs_queue_policy.this :
      jsondecode(p.policy).Statement[0].Effect == "Deny" &&
      jsondecode(p.policy).Statement[0].Principal == "*" &&
      jsondecode(p.policy).Statement[0].Condition.Bool["aws:SecureTransport"] == "false"
    ])
    error_message = "every queue policy: Deny, Principal *, aws:SecureTransport = false"
  }
  assert {
    condition = alltrue([for k, p in aws_sqs_queue_policy.dlq :
      jsondecode(p.policy).Statement[0].Effect == "Deny" &&
      jsondecode(p.policy).Statement[0].Principal == "*" &&
      jsondecode(p.policy).Statement[0].Condition.Bool["aws:SecureTransport"] == "false"
    ])
    error_message = "every DLQ policy: Deny, Principal *, aws:SecureTransport = false"
  }
}

run "role_arn_with_star_is_refused" {
  command = plan
  variables {
    queues = { q = { producers = ["arn:aws:iam::123456789012:role/*"] } }
  }
  expect_failures = [var.queues]
}

run "role_arn_with_star_in_path_is_refused" {
  command = plan
  variables {
    queues = { q = { consumers = ["arn:aws:iam::123456789012:role/team/*"] } }
  }
  expect_failures = [var.queues]
}

run "role_arn_with_question_mark_is_refused" {
  command = plan
  variables {
    queues = { q = { consumers = ["arn:aws:iam::123456789012:role/a?b"] } }
  }
  expect_failures = [var.queues]
}

run "role_arn_with_path_is_accepted" {
  command = plan
  variables {
    queues = { q = { consumers = ["arn:aws:iam::123456789012:role/team/worker-1"] } }
  }
}

run "kms_key_arn_wildcard_is_refused" {
  command = plan
  variables {
    queues = { q = { sse = { mode = "kms", kms_key_arn = "*" } } }
  }
  expect_failures = [var.queues]
}

run "kms_key_arn_with_wildcard_parts_is_refused" {
  command = plan
  variables {
    queues = { q = { sse = { mode = "kms", kms_key_arn = "arn:aws:kms:*:*:key/*" } } }
  }
  expect_failures = [var.queues]
}

# EFFECTIVE equality: every policy the module produces (queue, DLQ, producer, consumer) must be exactly the policy
# built here from the inputs above. Not "contains", not "!= *": any extra statement, extra action or widened principal
# (string OR object) makes the encoded documents differ. The expected values are literals, independent of main.tf.
run "policies_equal_expected_statements" {
  command = apply

  assert {
    condition     = aws_sqs_queue_policy.this["orders"].policy == jsonencode({ Version = "2012-10-17", Statement = [{ Sid = "DenyInsecureTransport", Effect = "Deny", Principal = "*", Action = "sqs:*", Resource = "arn:aws:sqs:eu-west-1:123456789012:mock", Condition = { Bool = { "aws:SecureTransport" = "false" } } }, { Sid = "AllowProducers", Effect = "Allow", Principal = { AWS = ["arn:aws:iam::123456789012:role/api"] }, Action = ["sqs:SendMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"], Resource = "arn:aws:sqs:eu-west-1:123456789012:mock" }, { Sid = "AllowConsumers", Effect = "Allow", Principal = { AWS = ["arn:aws:iam::123456789012:role/worker"] }, Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"], Resource = "arn:aws:sqs:eu-west-1:123456789012:mock" }] })
    error_message = "orders queue policy must equal the expected policy exactly (Sids, Effects, Principals, Actions, Resources, Conditions)"
  }
  assert {
    condition     = aws_sqs_queue_policy.this["ledger"].policy == jsonencode({ Version = "2012-10-17", Statement = [{ Sid = "DenyInsecureTransport", Effect = "Deny", Principal = "*", Action = "sqs:*", Resource = "arn:aws:sqs:eu-west-1:123456789012:mock", Condition = { Bool = { "aws:SecureTransport" = "false" } } }, { Sid = "AllowConsumers", Effect = "Allow", Principal = { AWS = ["arn:aws:iam::123456789012:role/worker"] }, Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"], Resource = "arn:aws:sqs:eu-west-1:123456789012:mock" }] })
    error_message = "ledger queue policy must equal the expected policy exactly (Sids, Effects, Principals, Actions, Resources, Conditions)"
  }
  assert {
    condition     = aws_sqs_queue_policy.dlq["orders"].policy == jsonencode({ Version = "2012-10-17", Statement = [{ Sid = "DenyInsecureTransport", Effect = "Deny", Principal = "*", Action = "sqs:*", Resource = "arn:aws:sqs:eu-west-1:123456789012:mock", Condition = { Bool = { "aws:SecureTransport" = "false" } } }] })
    error_message = "orders DLQ policy must equal the expected policy exactly (Sids, Effects, Principals, Actions, Resources, Conditions)"
  }
  assert {
    condition     = aws_sqs_queue_policy.dlq["ledger"].policy == jsonencode({ Version = "2012-10-17", Statement = [{ Sid = "DenyInsecureTransport", Effect = "Deny", Principal = "*", Action = "sqs:*", Resource = "arn:aws:sqs:eu-west-1:123456789012:mock", Condition = { Bool = { "aws:SecureTransport" = "false" } } }] })
    error_message = "ledger DLQ policy must equal the expected policy exactly (Sids, Effects, Principals, Actions, Resources, Conditions)"
  }
  assert {
    condition     = aws_iam_policy.producer["orders"].policy == jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = ["sqs:SendMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"], Resource = "arn:aws:sqs:eu-west-1:123456789012:mock" }] })
    error_message = "orders producer IAM policy must equal the expected policy exactly (Sids, Effects, Principals, Actions, Resources, Conditions)"
  }
  assert {
    condition     = aws_iam_policy.consumer["orders"].policy == jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"], Resource = "arn:aws:sqs:eu-west-1:123456789012:mock" }] })
    error_message = "orders consumer IAM policy must equal the expected policy exactly (Sids, Effects, Principals, Actions, Resources, Conditions)"
  }
  assert {
    condition     = aws_iam_policy.consumer["ledger"].policy == jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"], Resource = "arn:aws:sqs:eu-west-1:123456789012:mock" }, { Effect = "Allow", Action = ["kms:Decrypt"], Resource = "arn:aws:kms:eu-west-1:123456789012:key/11111111-2222-3333-4444-555555555555" }] })
    error_message = "ledger consumer IAM policy must equal the expected policy exactly (Sids, Effects, Principals, Actions, Resources, Conditions)"
  }
  assert {
    condition     = length(aws_iam_policy.producer) == 1 && length(aws_iam_policy.consumer) == 2 && length(aws_sqs_queue_policy.this) == 2 && length(aws_sqs_queue_policy.dlq) == 2
    error_message = "exactly the expected policies exist"
  }
}
