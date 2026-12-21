#!/usr/bin/env bash
# infra-terraform-selftest.sh: hermetic selftest of infra-terraform-check.sh. No docker, no network.
# Provenance: candidate (drives the check over the real module files, one mutation per rule); ttl 2027-06-01.
# Control: the real tree passes. Each mutation edits ONE fact in a scratch copy and must turn the check RED
# with the named rule id in the output. Final line: `N ok, M failed`.
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"
check="$here/../infra-terraform-check.sh"
real="$(cd "$here/../../infra/terraform" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export COPYFILE_DISABLE=1
ok=0; bad=0
n=0

# ONE shared copy of the real tree; a mutant swaps one file and puts it back (fast, no per-mutant tree copy)
w="$tmp/tree"; mkdir -p "$w"; tar -C "$real" --exclude=.terraform --exclude=.cache -cf - . | tar -C "$w" -xf -
cur=""
fresh() { n=$((n + 1)); if [[ -n $cur ]]; then cp "$tmp/keep" "$w/$cur"; cur=""; fi; }
swap() { cur="$1"; cp "$w/$1" "$tmp/keep"; }
# key-shaped test strings are built at run time, never stored as literals in the tree
akia="AK""IA""$(printf 'ABCDEFGHIJKLMNOP')"; tok="$(printf 'FwoGZXIvYXdz%s' 'EXAMPLEtokenvalue')"; sk="$(printf 'wJalrXUtnFEMI%s' 'K7MDENGbPxRfiCYexample')"
sedf() { local f="$1" e="$2"; sed "$e" "$f" > "$f.new" && mv "$f.new" "$f"; }

# control: the real tree is green
fresh
if out="$(bash "$check" "$w" 2>&1)"; then echo "ok   control: real tree passes"; ok=$((ok + 1)); else echo "FAIL control"; echo "$out" | tail -n 5; bad=$((bad + 1)); fi

# mut <name> <rule> <file> <sed-expr>   (the expression must change the file, else the case itself is broken)
# addf <name> <rule> <relpath> <content>: a mutant that ADDS a file to the shared tree (removed again afterwards)
addf() {
  local name="$1" rule="$2" f="$3" body="$4" out rc
  fresh
  printf '%s\n' "$body" > "$w/$f"
  out="$(bash "$check" "$w" 2>&1)"; rc=$?
  /bin/rm -f "${w:?}/${f:?}"
  if [[ $rc -eq 1 && $out == *"FAIL $rule:"* ]]; then echo "ok   RED  $name"; ok=$((ok + 1)); else
    echo "FAIL $name (rc=$rc, wanted RED with $rule)"; echo "$out" | tail -n 3 | sed 's/^/     | /'; bad=$((bad + 1)); fi
  if [[ $rc -eq 1 && $out == *"FAIL $rule:"* ]]; then echo "MUTATION-RED: $name"; fi
}

mut() {
  local name="$1" rule="$2" f="$3" e="$4"
  fresh
  swap "$f"
  sedf "$w/$f" "$e"
  if cmp -s "$w/$f" "$tmp/keep"; then echo "FAIL $name (mutation changed nothing)"; bad=$((bad + 1)); return; fi
  local out rc
  out="$(bash "$check" "$w" 2>&1)"; rc=$?
  if [[ $rc -eq 1 && $out == *"FAIL $rule:"* ]]; then echo "ok   RED  $name"; ok=$((ok + 1)); else
    echo "FAIL $name (rc=$rc, wanted RED with $rule)"; echo "$out" | tail -n 3 | sed 's/^/     | /'; bad=$((bad + 1)); fi
  if [[ $rc -eq 1 && $out == *"FAIL $rule:"* ]]; then echo "MUTATION-RED: $name"; fi
}

mut "R1 provider unpinned (>=)"          R1 modules/sqs-queue/terraform.tf 's/version = "= 6.74.0"/version = ">= 6.74.0"/'
mut "R1 required_version unbounded"      R1 envs/example/terraform.tf      's/, < 2.0.0//'
mut "R1 provider differs from image.lock" R1 envs/bootstrap/terraform.tf   's/"= 6.74.0"/"= 6.73.0"/'
# R2: keep only 3 h1 hashes (fewer than the 4 platforms), awk, portable
fresh; swap envs/example/.terraform.lock.hcl; awk '/"h1:/ {c++; if (c>3) next} {print}' "$tmp/keep" > "$w/envs/example/.terraform.lock.hcl"
out="$(bash "$check" "$w" 2>&1)"; rc=$?
if [[ $rc -eq 1 && $out == *"FAIL R2:"* ]]; then echo "ok   RED  R2 lock loses one platform hash"; ok=$((ok + 1)); else echo "FAIL R2 lock (rc=$rc)"; bad=$((bad + 1)); fi
mut "R2 lock pins another version"       R2 envs/example/.terraform.lock.hcl 's/^\( *version *= *\)"6.74.0"/\1"6.73.0"/'
mut "R3 backend encrypt=false"           R3 envs/example/backend.tf        's/encrypt *= true/encrypt = false/'
mut "R3 backend use_lockfile=false"      R3 envs/example/backend.tf        's/use_lockfile = true/use_lockfile = false/'
mut "R3 backend adds dynamodb_table"     R3 envs/example/backend.tf        's/use_lockfile = true/use_lockfile = true\n    dynamodb_table = "locks"/'
mut "R4 real-looking key env in Makefile" R4 Makefile                      "s/AWS_SECRET_ACCESS_KEY=offline/AWS_SECRET_ACCESS_KEY=$sk/"
mut "R4 static access key in provider"   R4 envs/example/providers.tf      "s/region = var.region/region = var.region\n  access_key = \"$akia\"/"
mut "R4 session token env in Makefile"   R4 Makefile                      "s/-e AWS_SECRET_ACCESS_KEY=offline/-e AWS_SECRET_ACCESS_KEY=offline -e AWS_SESSION_TOKEN=$tok/"
mut "R4 token literal in provider"       R4 envs/example/providers.tf      "s/region = var.region/region = var.region\n  session_token = \"$tok\"/"
mut "R6 DLQ TLS deny flipped to true"    R6 modules/sqs-queue/main.tf      '/aws_sqs_queue_policy" "dlq"/,$ s/"aws:SecureTransport" = "false"/"aws:SecureTransport" = "true"/'
mut "R6 role ARN wildcard check removed" R6 modules/sqs-queue/variables.tf 's/\[\*?\]/[x]/'
mut "R7 prevent_destroy off on both"     R7 modules/state-backend/main.tf  's/prevent_destroy = true/prevent_destroy = false/'
mut "R7 prevent_destroy off on KMS key"  R7 modules/state-backend/main.tf  '/aws_kms_key" "state"/,/^}/ s/prevent_destroy = true/prevent_destroy = false/'
mut "R9 duplicate key in image.lock"     R9 image.lock                     's/^verified_utc = .*/&\ntofu.version = 9.9.9/'
mut "R10 docs read the module lock file" R10 .terraform-docs.yml           's/lockfile: false/lockfile: true/'
addf "R11 extra.tf with a second queue policy" R11 modules/sqs-queue/extra.tf 'resource "aws_sqs_queue_policy" "extra" {
  for_each  = aws_sqs_queue.this
  queue_url = each.value.id
  policy    = jsonencode({ Statement = [{ Effect = "Allow", Principal = { AWS = ["*"] }, Action = "sqs:*", Resource = each.value.arn }] })
}'
addf "R11 extra override file in a module" R11 modules/state-backend/zz_override.tf 'variable "x" {}'
addf "R11 extra file in envs/example"    R11 envs/example/extra.tf 'resource "aws_sqs_queue_policy" "p" {}'
addf "R11 stray tf.json in a module"     R11 modules/sqs-queue/extra.tf.json '{}'
mut "R6 Allow principal AWS = [star]"    R6 modules/sqs-queue/main.tf      's/Principal = { AWS = each.value.producers }/Principal = { AWS = ["*"] }/'
mut "R6 Allow principal AWS = star"      R6 modules/sqs-queue/main.tf      's/Principal = { AWS = each.value.consumers }/Principal = { AWS = "*" }/'
mut "R6 wildcard hidden by whitespace"   R6 modules/sqs-queue/main.tf      's/Principal = { AWS = each.value.consumers }/Principal = {AWS=[ "arn:aws:iam::123456789012:role\/x",\n   "*"  ]}/'
mut "R11 extra resource block in main.tf" R11 modules/sqs-queue/main.tf     's/^locals {/resource "aws_sqs_queue_policy" "extra" {\n}\n\nlocals {/'
mut "R6 kms_key_arn format check removed" R6 modules/sqs-queue/variables.tf 's/kms:\[a-z0-9-\]+:\[0-9\]{12}:(key|alias)/kms:.+/'
mut "R7 force_destroy removed"           R7 modules/state-backend/main.tf  's/force_destroy = false/force_destroy = true/'
mut "R6 wildcard spelled as a unicode escape" R6 modules/sqs-queue/main.tf 's/Principal = { AWS = each.value.producers }/Principal = { AWS = "\\u002a" }/'
mut "R6 equality test run removed"       R6 modules/sqs-queue/tests/sqs.tftest.hcl 's/policies_equal_expected_statements/policies_other/'
mut "R5 module declares a provider"      R5 modules/sqs-queue/main.tf      's/^locals {/provider "aws" {\n}\n\nlocals {/'
mut "R6 TLS deny condition renamed"      R6 modules/sqs-queue/main.tf      's/aws:SecureTransport/aws:Other/g'
mut "R6 wildcard principal in an Allow"  R6 modules/sqs-queue/main.tf      's/Effect    = "Deny"/Effect    = "Allow"/'
mut "R6 DLQ retention validation gone"   R6 modules/sqs-queue/variables.tf 's/dlq_message_retention_seconds >= q.message_retention_seconds/true/'
mut "R6 redrive allow policy gone"       R6 modules/sqs-queue/main.tf      's/aws_sqs_queue_redrive_allow_policy/aws_sqs_queue_redrive_other/g'
mut "R7 public access block off"         R7 modules/state-backend/main.tf  's/block_public_policy     = true/block_public_policy     = false/'
mut "R7 versioning suspended"            R7 modules/state-backend/main.tf  's/status = "Enabled"/status = "Suspended"/'
mut "R7 key rotation off"                R7 modules/state-backend/main.tf  's/enable_key_rotation     = true/enable_key_rotation     = false/'
mut "R8 OIDC permission dropped"         R8 ci/terraform.yml               's/id-token: write/id-token: none/g'
mut "R8 action unpinned"                 R8 ci/terraform.yml               's/actions\/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1/actions\/checkout@v7/'
mut "R8 apply not restricted to main"    R8 ci/terraform.yml               "s#github.ref == 'refs/heads/main'#true#"
mut "R8 drift becomes scheduled"         R8 ci/terraform.yml               's/^  workflow_dispatch:/  schedule:\n    - cron: "0 3 * * *"\n  workflow_dispatch:/'
mut "R8 static key secret in workflow"   R4 ci/terraform.yml               's/role-to-assume: ${{ vars.TF_APPLY_ROLE_ARN }}/aws-access-key-id: ${{ secrets.AWS_ACCESS_KEY_ID }}/'
mut "R9 image loses its digest"          R9 image.lock                     's/^\(trivy.image = .*\)@sha256:[0-9a-f]*/\1/'
mut "R9 image tag differs from version"  R9 image.lock                     's/^tofu.version = .*/tofu.version = 1.13.9/'
mut "R10 tflint ruleset pin changed"     R10 .tflint.hcl                   's/version = "0.50.0"/version = "0.49.0"/'
mut "R10 Makefile loses check-fast"      R10 Makefile                      's/^check-fast:/checkfast:/'
mut "R10 module README loses docs markers" R10 modules/sqs-queue/README.md 's/BEGIN_TF_DOCS/BEGIN_X/'
mut "R10 policy deny rule file emptied"  R10 policy/plan.rego              's/deny contains/denyx contains/g'

# empty-list guard: with no envs the per-env loops are vacuous, so the check itself must go RED
fresh; swap envs/example/terraform.tf; cp "$w/envs/example/terraform.tf" "$tmp/k2"
mkdir -p "$tmp/moved"; mv "$w/envs/bootstrap" "$tmp/moved/"; mv "$w/envs/example" "$tmp/moved/"
out="$(bash "$check" "$w" 2>&1)"; rc=$?
mv "$tmp/moved/bootstrap" "$w/envs/"; mv "$tmp/moved/example" "$w/envs/"
if [[ $rc -eq 1 && $out == *"FAIL R1:"* ]]; then echo "ok   RED  R1 no envs at all (empty list)"; ok=$((ok + 1)); else echo "FAIL empty envs (rc=$rc)"; bad=$((bad + 1)); fi
fresh
echo "$ok ok, $bad failed"
[[ $bad -eq 0 ]]
