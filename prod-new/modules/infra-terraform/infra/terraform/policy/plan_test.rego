# Provenance: candidate (tests of plan.rego); ttl 2027-06-01.
package main

import rego.v1

queue(sse, kms) := {"resource_changes": [{
	"address": "aws_sqs_queue.this[\"q\"]", "type": "aws_sqs_queue",
	"change": {"actions": ["create"], "after": {"sqs_managed_sse_enabled": sse, "kms_master_key_id": kms}},
}]}

policy_plan(p) := {"resource_changes": [{
	"address": "aws_sqs_queue_policy.this[\"q\"]", "type": "aws_sqs_queue_policy",
	"change": {"actions": ["create"], "after": {"policy": json.marshal(p)}},
}]}

tls := {"Effect": "Deny", "Principal": "*", "Action": "sqs:*", "Condition": {"Bool": {"aws:SecureTransport": "false"}}}

test_encrypted_queue_passes if {
	count(deny) == 0 with input as queue(true, null)
	count(deny) == 0 with input as queue(null, "arn:aws:kms:eu-west-1:1:key/k")
}

test_kms_key_unknown_until_apply_fails_closed if {
	i := {"resource_changes": [{"address": "q", "type": "aws_sqs_queue", "change": {"actions": ["create"], "after": {"sqs_managed_sse_enabled": null}, "after_unknown": {"kms_master_key_id": true}}}]}
	count(deny) == 1 with input as i
}

test_unencrypted_queue_denied if {
	count(deny) == 1 with input as queue(null, null)
}

test_wildcard_allow_denied if {
	p := {"Statement": [tls, {"Effect": "Allow", "Principal": "*", "Action": "sqs:SendMessage"}]}
	some msg in deny with input as policy_plan(p)
	contains(msg, "wildcard principal")
}

test_missing_tls_deny_denied if {
	p := {"Statement": [{"Effect": "Allow", "Principal": {"AWS": ["arn:aws:iam::1:role/a"]}, "Action": "sqs:SendMessage"}]}
	some msg in deny with input as policy_plan(p)
	contains(msg, "SecureTransport")
}

test_good_policy_passes if {
	p := {"Statement": [tls, {"Effect": "Allow", "Principal": {"AWS": ["arn:aws:iam::1:role/a"]}, "Action": "sqs:SendMessage"}]}
	plan := object.union(policy_plan(p), {"resource_changes": array.concat(policy_plan(p).resource_changes, queue(true, null).resource_changes)})
	count(deny) == 0 with input as plan
}

test_static_key_denied if {
	i := {"resource_changes": [{"address": "aws_iam_access_key.k", "type": "aws_iam_access_key", "change": {"actions": ["create"], "after": {}}}]}
	some msg in deny with input as i
	contains(msg, "access keys are forbidden")
}

test_public_access_block_denied if {
	i := {"resource_changes": [{"address": "b", "type": "aws_s3_bucket_public_access_block", "change": {"actions": ["create"], "after": {"block_public_acls": true, "block_public_policy": false, "ignore_public_acls": true, "restrict_public_buckets": true}}}]}
	count(deny) == 1 with input as i
}

res(t, n) := {"address": sprintf("%s.%d", [t, n]), "type": t, "change": {"actions": ["create"], "after": {"sqs_managed_sse_enabled": true}}}

test_inventory_good_passes if {
	i := {"resource_changes": [res("aws_sqs_queue", 1), res("aws_sqs_queue", 2), res("aws_sqs_queue_policy", 1), res("aws_sqs_queue_policy", 2)]}
	count(deny) == 0 with input as i
}

test_unlisted_resource_type_denied if {
	i := {"resource_changes": [res("aws_iam_user", 1)]}
	some msg in deny with input as i
	contains(msg, "allowed inventory")
}

test_second_queue_policy_denied if {
	i := {"resource_changes": [res("aws_sqs_queue", 1), res("aws_sqs_queue_policy", 1), res("aws_sqs_queue_policy", 2)]}
	some msg in deny with input as i
	contains(msg, "overwrites the TLS deny")
}
