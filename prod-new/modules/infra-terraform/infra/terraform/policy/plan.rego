# Provenance: candidate (org rules over a plan JSON); ttl 2027-06-01. Sources: SQS security best practices,
# CIS AWS Foundations (S3 public access, no static keys). Not tied to a ratified invariant.
package main

import rego.v1

created contains rc if {
	some rc in input.resource_changes
	some a in rc.change.actions
	a in {"create", "update"}
}

by_type(t) := {rc | some rc in created; rc.type == t}

# static keys are never created
deny contains msg if {
	some rc in by_type("aws_iam_access_key")
	msg := sprintf("%s: IAM access keys are forbidden, use OIDC roles", [rc.address])
}

# every queue is encrypted: SSE-SQS on, or an SSE-KMS key known at plan time (an unknown key fails closed)
deny contains msg if {
	some rc in by_type("aws_sqs_queue")
	not rc.change.after.sqs_managed_sse_enabled == true
	not kms_set(rc.change.after)
	msg := sprintf("%s: SQS queue without SSE-SQS or SSE-KMS", [rc.address])
}

kms_set(after) if is_string(after.kms_master_key_id)

# NOTE: queue and IAM policy bodies embed the queue ARN, so on a REAL plan they are unknown until apply and the
# rules below see nothing there; the module's `tofu test` (mock apply) proves those bodies. These rules bite when the
# policy is known (literal ARNs) and are unit-tested in plan_test.rego.
# no Allow statement with a wildcard principal on a queue policy
deny contains msg if {
	some rc in by_type("aws_sqs_queue_policy")
	pol := json.unmarshal(rc.change.after.policy)
	some s in pol.Statement
	s.Effect == "Allow"
	wildcard_principal(s.Principal)
	msg := sprintf("%s: Allow statement with wildcard principal", [rc.address])
}

wildcard_principal("*")

wildcard_principal(p) if p.AWS == "*"

wildcard_principal(p) if "*" in p.AWS

# every queue policy denies plain HTTP
deny contains msg if {
	some rc in by_type("aws_sqs_queue_policy")
	pol := json.unmarshal(rc.change.after.policy)
	not tls_deny(pol)
	msg := sprintf("%s: queue policy lacks the aws:SecureTransport deny", [rc.address])
}

tls_deny(pol) if {
	some s in pol.Statement
	s.Effect == "Deny"
	s.Condition.Bool["aws:SecureTransport"] == "false"
}

# public access block fully on
deny contains msg if {
	some rc in by_type("aws_s3_bucket_public_access_block")
	some k in ["block_public_acls", "block_public_policy", "ignore_public_acls", "restrict_public_buckets"]
	not rc.change.after[k] == true
	msg := sprintf("%s: %s must be true", [rc.address, k])
}

# no IAM policy statement with Action * on Resource *
deny contains msg if {
	some rc in by_type("aws_iam_policy")
	pol := json.unmarshal(rc.change.after.policy)
	some s in pol.Statement
	s.Effect == "Allow"
	s.Action == "*"
	s.Resource == "*"
	msg := sprintf("%s: Allow * on * is forbidden", [rc.address])
}

# Plan-level inventory (the effective resources, whatever files declared them): only these types may be planned, and
# SQS keeps ONE policy per queue, so a second aws_sqs_queue_policy would silently replace the TLS deny.
allowed_types := {
	"aws_iam_policy", "aws_iam_role_policy_attachment", "aws_sqs_queue", "aws_sqs_queue_policy",
	"aws_sqs_queue_redrive_allow_policy", "aws_sqs_queue_redrive_policy",
	"aws_kms_alias", "aws_kms_key", "aws_s3_bucket", "aws_s3_bucket_lifecycle_configuration",
	"aws_s3_bucket_ownership_controls", "aws_s3_bucket_policy", "aws_s3_bucket_public_access_block",
	"aws_s3_bucket_server_side_encryption_configuration", "aws_s3_bucket_versioning",
}

all_of(t) := {rc | some rc in input.resource_changes; rc.type == t}

deny contains msg if {
	some rc in input.resource_changes
	not rc.type in allowed_types
	msg := sprintf("%s: resource type %s is not in the allowed inventory", [rc.address, rc.type])
}

deny contains msg if {
	count(all_of("aws_sqs_queue_policy")) > count(all_of("aws_sqs_queue"))
	msg := "more aws_sqs_queue_policy resources than queues: a second policy overwrites the TLS deny"
}
