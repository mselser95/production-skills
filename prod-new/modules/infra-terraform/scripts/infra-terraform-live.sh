#!/usr/bin/env bash
# infra-terraform-live.sh: runs the REAL validators in their pinned images over the files, plus the proofs that
# the container gates are not vacuous. Needs docker and the provider registry (hash-checked against the lock); needs
# NO cloud account. NOT part of the hermetic selftest. Usage: bash scripts/infra-terraform-live.sh
# Mutations are applied in place and ALWAYS restored (trap).
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"
U="$(cd "$here/../infra/terraform" && pwd)"
cd "$U" || exit 1
ok=0; bad=0
res() { if [[ $1 == 0 ]]; then echo "ok   $2"; ok=$((ok + 1)); else echo "FAIL $2"; bad=$((bad + 1)); fi; }
tmpd="$(mktemp -d "${TMPDIR:-/tmp}/infra-terraform-live.XXXXXX")"; bak="$tmpd/files"; logs="$tmpd/logs"; mkdir -p "$bak" "$logs"
restore() { local p; for p in "$bak"/*.path; do [[ -e $p ]] || continue; cp "${p%.path}" "$(cat "$p")"; done; }
trap 'restore; rm -rf "$tmpd"' EXIT
stash() { local k; k="$(echo "$1" | tr / _)"; cp "$1" "$bak/$k"; echo "$U/$1" > "$bak/$k.path"; }

echo "== real validators (make verify test)"
make verify > "$logs/verify.log" 2>&1; res $? "make verify (fmt, validate, tflint, trivy, terraform-docs --output-check, conftest verify+test on offline plan JSON)"
tail -n 5 "$logs/verify.log"
make test > "$logs/test.log" 2>&1; res $? "make test (tofu test with mock_provider, no credentials; hermetic selftest)"
grep -E 'Success!|Failure' "$logs/test.log" | head -n 4

echo "== lock covers the four platforms (providers lock must leave the lock byte-identical)"
stash envs/example/.terraform.lock.hcl
TOFU="$(sed -n 's/^tofu.image = //p' image.lock)"
docker run --rm --init --cpus 1 --pids-limit 800 --user "$(id -u):$(id -g)" -e HOME=/tmp -e TF_PLUGIN_CACHE_DIR=/work/.cache/plugins \
  -v "$U":/work -w /work/envs/example --entrypoint tofu "$TOFU" providers lock \
  -platform=linux_amd64 -platform=linux_arm64 -platform=darwin_amd64 -platform=darwin_arm64 > /dev/null 2>&1
cmp -s envs/example/.terraform.lock.hcl "$bak/envs_example_.terraform.lock.hcl"; res $? "lock unchanged by providers lock for 4 platforms"

echo "== non-vacuity: each container gate goes RED on a broken input"
# conftest: an unencrypted queue in the plan JSON
CT="$(sed -n 's/^conftest.image = //p' image.lock)"
sed 's/"sqs_managed_sse_enabled": *true/"sqs_managed_sse_enabled": false/g' .cache/plan.json > .cache/plan-bad.json
docker run --rm --init --cpus 1 --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$U":/work -w /work "$CT" test -p policy .cache/plan-bad.json > /dev/null 2>&1 && r=1 || r=0
res "$r" "conftest RED on a plan with an unencrypted queue"
# conftest verify: delete the unencrypted-queue rule, its rego unit test must go RED
stash policy/plan.rego
sed 's/not kms_set(rc.change.after)/false/' policy/plan.rego > policy/plan.rego.new && mv policy/plan.rego.new policy/plan.rego
docker run --rm --init --cpus 1 --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$U":/work -w /work "$CT" verify -p policy > /dev/null 2>&1 && r=1 || r=0
res "$r" "conftest verify RED when the encryption rule is disabled"
restore
# tofu test: drop the TLS deny from the module, the mock_provider test must go RED
stash modules/sqs-queue/main.tf
sed 's/"aws:SecureTransport" = "false"/"aws:SecureTransport" = "true"/' modules/sqs-queue/main.tf > modules/sqs-queue/main.tf.new && mv modules/sqs-queue/main.tf.new modules/sqs-queue/main.tf
make test > "$logs/test-mut.log" 2>&1 && r=1 || r=0
res "$r" "tofu test RED when the TLS deny condition is flipped"
restore
# trivy: a public bucket ACL-less policy is not enough, make the public access block off
stash modules/state-backend/main.tf
sed 's/block_public_policy     = true/block_public_policy     = false/' modules/state-backend/main.tf > modules/state-backend/main.tf.new && mv modules/state-backend/main.tf.new modules/state-backend/main.tf
make trivy > "$logs/trivy-mut.log" 2>&1 && r=1 || r=0
res "$r" "trivy config RED when the public access block is weakened"
restore
# fmt
stash modules/sqs-queue/outputs.tf
printf 'output   "x"   {\nvalue=1\n}\n' >> modules/sqs-queue/outputs.tf
make check-fast > "$logs/fmt-mut.log" 2>&1 && r=1 || r=0
res "$r" "fmt -check RED on a misformatted file"
restore
# terraform-docs: add a variable without regenerating
stash modules/state-backend/variables.tf
printf 'variable "extra" {\n  description = "x"\n  type        = string\n  default     = ""\n}\n' >> modules/state-backend/variables.tf
make docs > "$logs/docs-mut.log" 2>&1 && r=1 || r=0
res "$r" "terraform-docs --output-check RED on a stale README"
restore
# tflint: unused declaration
stash modules/state-backend/variables.tf
printf 'variable "unused_thing" {\n  description = "x"\n  type        = string\n  default     = ""\n}\n' >> modules/state-backend/variables.tf
make lint > "$logs/lint-mut.log" 2>&1 && r=1 || r=0
res "$r" "tflint RED on an unused variable"
restore

# effective-policy equality: three ways to sneak a wildcard into the ONE queue policy must turn `tofu test` RED
stash modules/sqs-queue/main.tf
i=0
for mutant in \
  's#Principal = { AWS = each.value.producers }#Principal = { AWS = "*" }#' \
  's#"sqs:SendMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"\]#"sqs:SendMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl", "sqs:PurgeQueue"]#' \
  's#length(each.value.consumers) == 0 ? \[\] : \[{#[{ Sid = "x", Effect = "Allow", Principal = { AWS = "*" }, Action = "sqs:*", Resource = aws_sqs_queue.this[each.key].arn }], length(each.value.consumers) == 0 ? [] : [{#'; do
  i=$((i + 1))
  sed "$mutant" modules/sqs-queue/main.tf > modules/sqs-queue/main.tf.new
  if cmp -s modules/sqs-queue/main.tf.new modules/sqs-queue/main.tf; then echo "FAIL equality mutant $i changed nothing"; bad=$((bad + 1)); continue; fi
  mv modules/sqs-queue/main.tf.new modules/sqs-queue/main.tf
  make test > "$logs/eq-$i.log" 2>&1 && r=1 || r=0
  res "$r" "tofu test RED on queue-policy mutant $i (wildcard principal / extra action / extra statement)"
  restore
done
echo "$ok ok, $bad failed"
[[ $bad -eq 0 ]]
