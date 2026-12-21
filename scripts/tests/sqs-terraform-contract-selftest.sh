#!/usr/bin/env bash
# sqs-terraform-contract-selftest.sh -- the broker-sqs -> infra-terraform contract.
#
# broker-sqs renders sqs/terraform/queues.auto.tfvars.json from sqs/queues.yaml; infra-terraform's
# sqs-queue module test (`contract_fixture_loads`) loads a fixture of that file. The fixture must
# be EXACTLY what broker-sqs's own generator renders for its shipped queues.yaml, byte for byte:
# otherwise the tofu test proves a contract nobody emits. Cases: (1) generator output for the
# shipped queues.yaml == the committed sqs/terraform file == the infra-terraform fixture;
# (2) mutant: one field changed in a COPY of queues.yaml renders output that differs from the
# fixture (the compare would go RED); (3) the fixture is non-empty.
# provenance: candidate
# ttl: 2027-01-20
# Usage: bash scripts/tests/sqs-terraform-contract-selftest.sh
# Exit:  0 all cases behaved; 1 a case failed; 2 cannot run.
set -uo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
sqs="$repo/prod-new/modules/broker-sqs"
gen="$sqs/scripts/gen-sqs.py"
fix="${SQS_CONTRACT_FIXTURE:-$repo/prod-new/modules/infra-terraform/infra/terraform/modules/sqs-queue/tests/fixtures/queues.auto.tfvars.json}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/sqs-contract.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
command -v python3 >/dev/null || { echo "sqs-contract: python3 is required"; exit 2; }
[[ -f "$gen" && -f "$sqs/sqs/queues.yaml" && -f "$fix" ]] || { echo "sqs-contract: generator, queues.yaml or fixture missing"; exit 2; }
fail=0; n_ok=0; n_ko=0
ok() { echo "ok   $1"; n_ok=$((n_ok + 1)); }
ko() { echo "FAIL $1"; fail=1; n_ko=$((n_ko + 1)); }
render() { # $1 = queues.yaml -> $2 = output dir
  mkdir -p "$2/terraform" && cp "$1" "$2/queues.yaml" && python3 -I "$gen" --root "$2" >/dev/null 2>"$2/err"
}
render "$sqs/sqs/queues.yaml" "$tmp/ctl" || { echo "sqs-contract: generator failed on the shipped queues.yaml"; cat "$tmp/ctl/err"; exit 2; }
out="$tmp/ctl/terraform/queues.auto.tfvars.json"
cmp -s "$out" "$fix" && ok "fixture == generator output for the shipped queues.yaml" \
  || ko "fixture differs from what broker-sqs renders (regenerate: make -C prod-new/modules/broker-sqs/sqs gen, copy to the fixture)"
cmp -s "$out" "$sqs/sqs/terraform/queues.auto.tfvars.json" && ok "committed sqs/terraform file == generator output" \
  || ko "broker-sqs's committed queues.auto.tfvars.json is stale"
[[ -s "$fix" ]] && grep -q '"queues"' "$fix" && ok "fixture non-empty" || ko "fixture empty or without a queues key"
# mutant (awk, not GNU-only `sed 0,/re/`: BSD sed has no 0,addr): change one number in a copy of queues.yaml; the render must move away from the fixture
awk '!d && /visibility_timeout_seconds: *[0-9]+/ { sub(/visibility_timeout_seconds: *[0-9]+/, "visibility_timeout_seconds: 61"); d = 1 } { print }' "$sqs/sqs/queues.yaml" >"$tmp/mut.yaml"
cmp -s "$tmp/mut.yaml" "$sqs/sqs/queues.yaml" && { echo "sqs-contract: mutation did not change queues.yaml"; exit 2; }
if render "$tmp/mut.yaml" "$tmp/mut" && ! cmp -s "$tmp/mut/terraform/queues.auto.tfvars.json" "$fix"; then
  echo "MUTATION-RED: visibility-timeout-changed"
  ok "mutant (visibility_timeout_seconds changed) renders differently from the fixture: compare goes RED"
else ko "mutant output still equals the fixture: the compare is vacuous"; fi
echo "sqs-terraform-contract selftest: $n_ok ok, $n_ko failed"
exit "$fail"
