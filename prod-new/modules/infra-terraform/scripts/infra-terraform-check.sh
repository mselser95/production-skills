#!/usr/bin/env bash
# infra-terraform-check.sh: hermetic static gate for infra/terraform. No docker, no network, seconds.
# Usage: infra-terraform-check.sh [UNIT_DIR]   (default: <script dir>/../infra/terraform)
# Exit 0 = every rule holds; 1 = at least one FAIL. Last line: `N ok, M failed`.
# No grep anywhere: every file is read ONCE into a variable and matched with bash `[[ =~ ]]`, so the result is the
# same under GNU and busybox userlands and a tool error can never read as "no match". An unreadable file FAILs.
# Rules (each has a mutation in scripts/tests/infra-terraform-selftest.sh):
#  R1 exact provider pins, bounded required_version     R2 lock file: pin version, >= 4 h1 hashes (4 platforms)
#  R3 backend: use_lockfile + encrypt + kms, no dynamodb R4 no static cloud keys or tokens anywhere in the tree
#  R5 modules carry no provider/backend blocks          R6 sqs-queue: TLS deny VALUE on both policies, SSE, no Allow wildcard
#  R7 state-backend: versioning, kms, public block, TLS, prevent_destroy on bucket AND key
#  R8 CI workflow: OIDC, main-only apply, SHA pins, drift manual   R9 image.lock: digest-pinned, versions agree, no dup keys
#  R10 tflint ruleset pinned, Makefile targets, docs markers, policy files
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"
U="${1:-$here/../infra/terraform}"
U="$(cd "$U" && pwd)"
NL=$'\n'
ok=0; bad=0
pass() { ok=$((ok + 1)); }
fail() { echo "FAIL $1"; bad=$((bad + 1)); }
# bash 3.2 has no associative arrays: a cache of two parallel indexed arrays, searched linearly (the file set is small).
TXT_K=(); TXT_V=(); TXTV=""
# slurp <file> -> TXTV = "\n" + content (so a line start is the 2 chars "\n<x>"); returns 1 when unreadable
slurp() {
  local i
  for ((i = 0; i < ${#TXT_K[@]}; i++)); do
    if [[ ${TXT_K[i]} == "$1" ]]; then TXTV=${TXT_V[i]}; return 0; fi
  done
  [[ -r $1 && -f $1 ]] || return 1
  local c; c="$(<"$1")"; TXTV="$NL$c"
  TXT_K+=("$1"); TXT_V+=("$TXTV")
}
need() { # rule file ERE ; a line start is written ${NL}
  if ! slurp "$2"; then fail "$1: cannot read $2"; return; fi
  if [[ $TXTV =~ $3 ]]; then pass; else fail "$1: $2 lacks /$3/"; fi
}
refuse() {
  if ! slurp "$2"; then fail "$1: cannot read $2"; return; fi
  if [[ $TXTV =~ $3 ]]; then fail "$1: $2 matches forbidden /$3/"; else pass; fi
}
count() { # count <file> <literal> -> number of occurrences of the literal
  slurp "$1" || { echo 0; return; }
  local t="$TXTV" r="${TXTV//"$2"/}"
  echo $(( (${#t} - ${#r}) / ${#2} ))
}
slurp "$U/image.lock" || { echo "FAIL R9: cannot read image.lock"; exit 1; }
lockval() { local re="${NL}$1 = ([^${NL}]*)"; slurp "$U/image.lock"; if [[ $TXTV =~ $re ]]; then echo "${BASH_REMATCH[1]}"; fi; }

mods=(); envs=()
for d in "$U"/modules/*/; do [[ -d $d ]] && mods+=("${d%/}"); done
for d in "$U"/envs/*/; do [[ -d $d ]] && envs+=("${d%/}"); done
roots=(${mods[@]+"${mods[@]}"} ${envs[@]+"${envs[@]}"})

# R1 pins (an empty or shrunken list must fail, not pass vacuously)
[[ -d $U/modules/sqs-queue && -d $U/modules/state-backend && -d $U/envs/example && -d $U/envs/bootstrap ]] && pass || fail "R1: expected modules sqs-queue, state-backend and envs example, bootstrap"
awsv="$(lockval aws_provider.version)"
[[ -n $awsv ]] && pass || fail "R1: image.lock has no aws_provider.version"
for d in ${roots[@]+"${roots[@]}"}; do
  f="$d/terraform.tf"
  need R1 "$f" "required_version *= *\">= *[0-9]+\\.[0-9]+\\.[0-9]+, *< *[0-9]+\\.[0-9]+\\.[0-9]+\""
  need R1 "$f" 'source *= *"hashicorp/aws"'
  need R1 "$f" "version *= *\"= ${awsv//./\\.}\""
done

# R2 lock files
for d in ${envs[@]+"${envs[@]}"}; do
  l="$d/.terraform.lock.hcl"
  need R2 "$l" "version *= *\"${awsv//./\\.}\""
  n="$(count "$l" '"h1:')"
  [[ $n -ge 4 ]] && pass || fail "R2: $l has $n h1 hashes, need >= 4 (linux+darwin, amd64+arm64)"
done

# R3 backend
nb=0
for d in ${envs[@]+"${envs[@]}"}; do
  b="$d/backend.tf"
  [[ -f $b ]] || continue
  nb=$((nb + 1))
  need R3 "$b" 'use_lockfile *= *true'
  need R3 "$b" 'encrypt *= *true'
  need R3 "$b" 'kms_key_id *= *"'
  refuse R3 "$b" 'dynamodb_table'
done
[[ $nb -ge 1 ]] && pass || fail "R3: no envs/*/backend.tf at all"

# R4 static keys and tokens, every file of the tree except caches and the rego that names the resource type
keyre='(AKIA|ASIA)[0-9A-Z]{16}|secrets\.AWS_|aws-(access-key-id|secret-access-key|session-token)'
namere='(AWS_[A-Z_]*(KEY|TOKEN)[A-Z_]*|aws_[a-z_]*(key|token)[a-z_]*|[A-Za-z_]*_token|access_key|secret_key)'
valre='[[:space:]]*[:=][[:space:]]*(["'"'"'][^"'"'"'$[:space:]]{4,}["'"'"']|[A-Za-z0-9/+_-]{8,})'
assignre="${namere}${valre}"
hits=""
nfiles=0
while IFS= read -r f; do
  nfiles=$((nfiles + 1))
  case "$f" in */plan.rego|*/plan_test.rego) continue ;; esac
  if ! slurp "$f"; then hits="$hits unreadable:$f"; continue; fi
  c="$TXTV"
  # the only allowed token is the literal placeholder `offline` (Makefile plan-json)
  c="${c//AWS_ACCESS_KEY_ID=offline/}"; c="${c//AWS_SECRET_ACCESS_KEY=offline/}"
  shopt -s nocasematch
  if [[ $c =~ $keyre || $c =~ $assignre ]]; then hits="$hits $f"; fi
  shopt -u nocasematch
done < <(find "$U" \( -name .terraform -o -name .cache \) -prune -o -type f -print)
[[ $nfiles -ge 20 ]] && pass || fail "R4: scanned only $nfiles files, the tree walk is broken"
[[ -z $hits ]] && pass || fail "R4: static cloud key/token material in:$hits"

# R5 modules: no provider/backend blocks
for d in ${mods[@]+"${mods[@]}"}; do
  for f in "$d"/*.tf; do
    [[ -f $f ]] || continue
    refuse R5 "$f" "${NL}[[:space:]]*(provider|backend) +\""
  done
done

# R6 sqs-queue: the effective TLS-deny value on BOTH queue policies (queue + DLQ), not just a token
q="$U/modules/sqs-queue/main.tf"
need R6 "$q" 'sqs_managed_sse_enabled'
need R6 "$q" 'kms_master_key_id'
need R6 "$q" 'aws_sqs_queue_redrive_allow_policy'
need R6 "$q" 'redrivePermission *= *"byQueue"'
refuse R6 "$q" 'AWS *= *"\*"'
nt="$(count "$q" 'aws:SecureTransport')"; nv="$(count "$q" 'Bool = { "aws:SecureTransport" = "false" }')"
[[ $nt -ge 2 && $nt -eq $nv ]] && pass || fail "R6: aws:SecureTransport appears $nt times, with the value \"false\" $nv times (need >= 2, equal: queue and DLQ policy)"
# every wildcard principal must belong to a Deny statement
if slurp "$q" && awk '/Effect *= *"/ {eff=$0} /Principal *= *"\*"/ { if (eff !~ /Deny/) bad=1; n++ } END {exit (bad || n < 2)}' "$q"; then pass; else fail "R6: wildcard Principal in a non-Deny statement, or fewer than 2 TLS-deny statements, in $q"; fi
need R6 "$U/modules/sqs-queue/variables.tf" 'must be IAM role ARNs'
need R6 "$U/modules/sqs-queue/variables.tf" 'dlq_message_retention_seconds *>= *q\.message_retention_seconds'
need R6 "$U/modules/sqs-queue/variables.tf" '\[\*\?\]'
need R6 "$U/modules/sqs-queue/variables.tf" 'kms:\[a-z0-9-\]\+:\[0-9\]\{12\}:\(key\|alias\)'
# principals, normalised: whitespace removed over ALL *.tf of the module. The ONLY quoted "*" allowed are the two
# TLS-deny principals; AWS = "*", AWS = ["*"], "*" inside any list or an Allow Principal = "*" each add one more.
allsqs=""
for f in "$U"/modules/sqs-queue/*.tf; do slurp "$f" && allsqs+="$TXTV"; done
norm="${allsqs//[[:space:]]/}"
r="${norm//'"*"'/}"; nstar=$(( (${#norm} - ${#r}) / 3 ))
[[ $norm =~ \\u[0-9a-fA-F]{4} ]] && fail "R6: \\u escape in sqs-queue *.tf (could spell a wildcard)" || pass
need R6 "$U/modules/sqs-queue/tests/sqs.tftest.hcl" 'policies_equal_expected_statements'
[[ $nstar -eq 2 ]] && pass || fail "R6: $nstar quoted wildcards in sqs-queue *.tf, expected exactly the 2 TLS-deny principals"

# R7 state-backend
s="$U/modules/state-backend/main.tf"
need R7 "$s" 'enable_key_rotation *= *true'
need R7 "$s" 'status *= *"Enabled"'
need R7 "$s" "${NL}[[:space:]]*force_destroy *= *false"
for k in block_public_acls block_public_policy ignore_public_acls restrict_public_buckets; do need R7 "$s" "$k *= *true"; done
need R7 "$s" 'sse_algorithm *= *"aws:kms"'
need R7 "$s" 'Bool = \{ "aws:SecureTransport" = "false" \}'
refuse R7 "$s" 'acl *= *"public'
# prevent_destroy must sit INSIDE the bucket and the key resource blocks
if awk '/^resource / {cur=$2 SUBSEP $3} /prevent_destroy *= *true/ {pd[cur]=1} END {exit !(pd["\"aws_s3_bucket\"" SUBSEP "\"state\""] && pd["\"aws_kms_key\"" SUBSEP "\"state\""])}' "$s"; then pass; else fail "R7: prevent_destroy = true missing on aws_s3_bucket.state or aws_kms_key.state"; fi

# R8 workflow
w="$U/ci/terraform.yml"
if slurp "$w"; then
  # the apply job's OWN block must carry the main-only guard, the prod environment and the OIDC permission
  ap="$(awk '/^  apply:/ {a=1; print; next} /^  [a-z-]+:/ {a=0} a' "$w")"
  [[ $ap == *"github.ref == 'refs/heads/main'"* ]] && pass || fail "R8: apply job lacks the main-only if"
  [[ $ap == *"environment: prod"* ]] && pass || fail "R8: apply job lacks environment: prod"
  [[ $ap == *"id-token: write"* ]] && pass || fail "R8: apply job lacks id-token: write"
  [[ $ap == *"role-to-assume:"* ]] && pass || fail "R8: apply job lacks role-to-assume"
  need R8 "$w" 'workflow_dispatch:'
  refuse R8 "$w" "${NL}[[:space:]]*schedule:"
  refuse R8 "$w" 'pull_request_target'
  refuse R8 "$w" 'terraform_wrapper|-auto-approve'
  unpinned=""; nuses=0
  while IFS= read -r line; do
    if [[ $line =~ ^[[:space:]]*-?[[:space:]]*uses:[[:space:]]*([^[:space:]]+) ]]; then
      nuses=$((nuses + 1)); ref="${BASH_REMATCH[1]}"
      [[ $ref =~ @[0-9a-f]{40}$ ]] || unpinned="$unpinned $ref"
    fi
  done < "$w"
  [[ $nuses -ge 4 && -z $unpinned ]] && pass || fail "R8: $nuses uses: lines, not pinned by 40-hex SHA:$unpinned"
  if awk '/^  apply:/ {a=1; next} /^  [a-z]+:/ {a=0} a && /pull_request/ {bad=1} END {exit bad}' "$w"; then pass; else fail "R8: apply job mentions pull_request"; fi
else fail "R8: $w missing"; fi

# R9 image.lock
for k in tofu terraform tflint trivy terraform_docs conftest; do
  img="$(lockval "$k.image")"
  [[ $img =~ @sha256:[0-9a-f]{64}$ ]] && pass || fail "R9: $k.image not pinned by sha256 digest: $img"
  [[ $img == *:latest@* ]] && fail "R9: $k.image uses latest"
  tag="${img#*:}"; tag="${tag%%@*}"; tag="${tag#v}"
  [[ -n $tag && $tag == "$(lockval "$k.version")" ]] && pass || fail "R9: $k.image tag $tag != $k.version"
done
need R9 "$U/image.lock" "${NL}tflint_ruleset_aws.version = "
# a duplicated key would make the "effective" value ambiguous
if awk -F' = ' '/^[^#]/ && NF>1 {c[$1]++} END {for (k in c) if (c[k]>1) bad=1; exit bad}' "$U/image.lock"; then pass; else fail "R9: duplicate key in image.lock"; fi

# R10 tooling config
rv="$(lockval tflint_ruleset_aws.version)"
need R10 "$U/.tflint.hcl" "version *= *\"${rv//./\\.}\""
need R10 "$U/.tflint.hcl" 'source *= *"github.com/terraform-linters/tflint-ruleset-aws"'
for t in check-fast verify test; do need R10 "$U/Makefile" "${NL}$t:"; done
for m in ${mods[@]+"${mods[@]}"}; do need R10 "$m/README.md" 'BEGIN_TF_DOCS'; done
need R10 "$U/.terraform-docs.yml" 'lockfile: *false'
[[ -f $U/policy/plan.rego && -f $U/policy/plan_test.rego ]] && pass || fail "R10: policy/plan.rego or plan_test.rego missing"
need R10 "$U/policy/plan.rego" 'deny contains'

# R11 exact inventory: every module/env dir is ALLOWLISTED by its entry set, and the resource blocks of ALL its *.tf
# are counted by type. An extra file (extra.tf, *_override.tf, *.tf.json) or an extra block is RED.
exact() { # rule dir ignore-lock names...
  local rule="$1" d="$2" ig="$3" e b want got; shift 3
  local -a l=()
  for e in "$d"/* "$d"/.[!.]*; do
    [[ -e $e ]] || continue
    b="${e##*/}"
    [[ $b == .terraform ]] && continue
    [[ $ig == 1 && $b == .terraform.lock.hcl ]] && continue
    [[ $ig == 1 && $b == errored_test.tfstate ]] && continue  # gitignored leftover of a failed `tofu test` teardown
    l+=("$b")
  done
  want="$(printf '%s\n' "$@" | sort | tr '\n' ' ')"
  got="$(printf '%s\n' ${l[@]+"${l[@]}"} | sort | tr '\n' ' ')"
  [[ $got == "$want" ]] && pass || fail "$rule: $d holds [$got], allowed exactly [$want]"
}
inv() { # dir expected... : counts of resource/data/module blocks by type across ALL *.tf of the dir
  local d="$1" want got; shift
  want="$(printf '%s\n' "$@" | sort | tr '\n' ' ')"
  got="$(awk '/^[[:space:]]*(resource|data) +"/ {k=$1; gsub(/"/,"",$2); c[k "." $2]++} /^[[:space:]]*module +"/ {c["module"]++} END {for (x in c) print x "=" c[x]}' "$d"/*.tf | sort | tr '\n' ' ')"
  [[ $got == "$want" ]] && pass || fail "R11: block inventory of $d is [$got], expected exactly [$want]"
}
exact R11 "$U/modules" 0 sqs-queue state-backend
exact R11 "$U/envs" 0 bootstrap example
exact R11 "$U/modules/sqs-queue" 1 README.md main.tf outputs.tf terraform.tf tests variables.tf
exact R11 "$U/modules/sqs-queue/tests" 0 fixtures sqs.tftest.hcl
exact R11 "$U/modules/sqs-queue/tests/fixtures" 0 queues.auto.tfvars.json
exact R11 "$U/modules/state-backend" 1 README.md main.tf outputs.tf terraform.tf tests variables.tf
exact R11 "$U/modules/state-backend/tests" 0 state.tftest.hcl
exact R11 "$U/envs/example" 0 .terraform.lock.hcl backend.tf main.tf outputs.tf providers.tf queues.auto.tfvars.json terraform.tf variables.tf
exact R11 "$U/envs/bootstrap" 0 .terraform.lock.hcl main.tf outputs.tf providers.tf terraform.tf variables.tf
inv "$U/modules/sqs-queue" resource.aws_iam_policy=2 resource.aws_iam_role_policy_attachment=2 resource.aws_sqs_queue=2 resource.aws_sqs_queue_policy=2 resource.aws_sqs_queue_redrive_allow_policy=1 resource.aws_sqs_queue_redrive_policy=1
inv "$U/modules/state-backend" data.aws_caller_identity=1 resource.aws_kms_alias=1 resource.aws_kms_key=1 resource.aws_s3_bucket=1 resource.aws_s3_bucket_lifecycle_configuration=1 resource.aws_s3_bucket_ownership_controls=1 resource.aws_s3_bucket_policy=1 resource.aws_s3_bucket_public_access_block=1 resource.aws_s3_bucket_server_side_encryption_configuration=1 resource.aws_s3_bucket_versioning=1
inv "$U/envs/example" module=1
inv "$U/envs/bootstrap" module=1

echo "$ok ok, $bad failed"
[[ $bad -eq 0 ]]
