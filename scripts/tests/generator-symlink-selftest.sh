#!/usr/bin/env bash
# generator-symlink-selftest.sh -- CWE-59: gen-sqs.py (broker-sqs) and kafka_conf.py (broker-kafka) never write
# or read through a symlink that leaves the root. Cases per generator: a symlinked output file is refused and the
# outside target is unchanged; a symlinked parent directory is refused likewise; a normal run is byte-identical to
# the shipped files; and one mutation per check (parent-inside-root, destination-not-a-symlink, and for kafka the
# read side) turns the refusal case RED on a COPY of the generator.
# provenance: candidate
# ttl: 2027-01-20
# Usage: bash scripts/tests/generator-symlink-selftest.sh
# Exit:  0 all cases behaved; 1 a case failed; 2 cannot run.
set -uo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
sqsm="$repo/prod-new/modules/broker-sqs"; kafm="$repo/prod-new/modules/broker-kafka"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/gen-symlink.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
command -v python3 >/dev/null || { echo "generator-symlink: python3 is required"; exit 2; }
python3 -I -c 'import yaml' 2>/dev/null || { echo "generator-symlink: PyYAML is required (kafka_conf.py imports it)"; exit 2; }
fail=0; n=0
ok() { echo "ok   $1"; n=$((n + 1)); }
ko() { echo "FAIL $1"; fail=1; n=$((n + 1)); }
edit() { # file old new: replace the first occurrence; refuse a no-op
  python3 -I -c '
import sys
p, old, new = sys.argv[1:4]
t = open(p).read()
if old not in t: sys.exit("no-op patch: %r not in %s" % (old, p))
open(p, "w").write(t.replace(old, new, 1))' "$@" || { echo "generator-symlink: vacuous mutation"; exit 2; }
}
newsqs() { # $1 = dir: a fresh sqs root + a copy of the generator ($1/gen.py) -> sets $root
  root="$1/root"; mkdir -p "$root/terraform" "$1/out"; cp "$sqsm/sqs/queues.yaml" "$root/"; cp "$sqsm/scripts/gen-sqs.py" "$1/gen.py"
}
newkaf() { # $1 = dir: a copy of the whole module -> sets $root; the generator copy is $root/scripts/kafka_conf.py
  root="$1/root"; mkdir -p "$1/out"; (cd "$kafm" && tar -cf - --exclude=.DS_Store --exclude=__pycache__ kafka scripts) | (mkdir -p "$root" && cd "$root" && tar -xf -)
}

# ---- gen-sqs.py ----
sqs_file() { # $1 = dir, $2 = optional old, $3 = new (mutation of the generator copy)
  newsqs "$1"; [[ -z ${2:-} ]] || edit "$1/gen.py" "$2" "$3"
  printf 'OUTSIDE\n' >"$1/out/target"; ln -s "$1/out/target" "$root/elasticmq.conf"
  python3 -I "$1/gen.py" --root "$root" >/dev/null 2>"$1/err"; rc=$?
}
sqs_dir() {
  newsqs "$1"; [[ -z ${2:-} ]] || edit "$1/gen.py" "$2" "$3"
  rmdir "$root/terraform"; ln -s "$1/out" "$root/terraform"
  python3 -I "$1/gen.py" --root "$root" >/dev/null 2>"$1/err"; rc=$?
}
SQS_P='if parent != top and not parent.startswith(top + os.sep):'; SQS_L='if os.path.islink(dest):'
t="$tmp/s1"; mkdir -p "$t"; sqs_file "$t"
if [[ $rc == 1 && $(<"$t/out/target") == OUTSIDE ]] && grep -q 'symlink' "$t/err"; then ok "sqs: a symlinked output file is refused, the target is unchanged"; else ko "sqs: symlinked output file (rc=$rc)"; fi
t="$tmp/s2"; mkdir -p "$t"; sqs_dir "$t"
if [[ $rc == 1 && ! -e "$t/out/queues.auto.tfvars.json" ]] && grep -q 'outside the root' "$t/err"; then ok "sqs: a symlinked parent directory is refused, nothing is written outside"; else ko "sqs: symlinked parent dir (rc=$rc)"; fi
t="$tmp/s3"; mkdir -p "$t"; newsqs "$t"; python3 -I "$t/gen.py" --root "$root" >/dev/null 2>&1; rc=$?
if [[ $rc == 0 ]] && cmp -s "$root/elasticmq.conf" "$sqsm/sqs/elasticmq.conf" && cmp -s "$root/terraform/queues.auto.tfvars.json" "$sqsm/sqs/terraform/queues.auto.tfvars.json"; then ok "sqs: a normal run is byte-identical to the shipped files"; else ko "sqs: normal run differs"; fi
t="$tmp/s4"; mkdir -p "$t"; sqs_file "$t" "$SQS_L" 'if False:'
if [[ $rc == 0 ]]; then ok "sqs: mutation (no symlink check) is no longer refused: RED"; else ko "sqs: mutation of the symlink check stayed green"; fi
t="$tmp/s5"; mkdir -p "$t"; sqs_dir "$t" "$SQS_P" 'if False:'
if [[ -e "$t/out/queues.auto.tfvars.json" ]]; then ok "sqs: mutation (no inside-root check) writes outside: RED"; else ko "sqs: mutation of the root check stayed green"; fi

# ---- kafka_conf.py ----
kaf_wfile() { # a symlinked output file of `write`
  newkaf "$1"; [[ -z ${2:-} ]] || edit "$root/scripts/kafka_conf.py" "$2" "$3"
  mkdir -p "$1/w"; printf 'OUTSIDE\n' >"$1/out/target"; ln -s "$1/out/target" "$1/w/server.dev.properties"
  python3 -I "$root/scripts/kafka_conf.py" write "$root/kafka/conf/values.yaml" "$1/w" >/dev/null 2>"$1/err"; rc=$?
}
kaf_pdir() { # `pin` with scripts/ a symlink to a directory outside the root holding a copy of kafka_conf.py
  newkaf "$1"; [[ -z ${2:-} ]] || edit "$root/scripts/kafka_conf.py" "$2" "$3"
  mkdir -p "$1/out/scripts"; cp "$root/scripts/kafka_conf.py" "$1/out/scripts/"; cp "$root/scripts/kafka_conf.py" "$1/gen.py"
  for p in kafka-up.sh kafka-py.sh kafka_topics.py kafka-live.sh; do cp "$root/scripts/$p" "$1/out/scripts/"; done
  cp "$1/out/scripts/kafka_conf.py" "$1/out/orig"; mv "$root/scripts" "$1/real"; ln -s "$1/out/scripts" "$root/scripts"
  python3 -I "$1/gen.py" pin "$root" >/dev/null 2>"$1/err"; rc=$?
}
kaf_rfile() { # a symlinked pinned file is not read: verify reports it
  newkaf "$1"; [[ -z ${2:-} ]] || edit "$root/scripts/kafka_conf.py" "$2" "$3"
  cp "$root/kafka/bootstrap/init.sh" "$1/out/init.sh"; rm "$root/kafka/bootstrap/init.sh"; ln -s "$1/out/init.sh" "$root/kafka/bootstrap/init.sh"
  python3 -I "$root/scripts/kafka_conf.py" verify "$root" >"$1/o" 2>&1; rc=$?
}
KAF_P='    if parent != top and not parent.startswith(top + os.sep):'; KAF_L='    if os.path.islink(dest):'
t="$tmp/k1"; mkdir -p "$t"; kaf_wfile "$t"
if [[ $rc != 0 && $(<"$t/out/target") == OUTSIDE ]] && grep -q 'symlink' "$t/err"; then ok "kafka: a symlinked output file is refused, the target is unchanged"; else ko "kafka: symlinked output file (rc=$rc)"; fi
t="$tmp/k2"; mkdir -p "$t"; kaf_pdir "$t"
if [[ $rc != 0 ]] && cmp -s "$t/out/scripts/kafka_conf.py" "$t/out/orig" && grep -q 'outside the root' "$t/err"; then ok "kafka: a symlinked parent directory is refused, the outside file is unchanged"; else ko "kafka: symlinked parent dir (rc=$rc)"; fi
t="$tmp/k3"; mkdir -p "$t"; kaf_rfile "$t"
if [[ $rc != 0 ]] && grep -q 'FAIL PINNED-FILES: refusing kafka/bootstrap/init.sh: it is a symlink' "$t/o"; then ok "kafka: a symlinked pinned file is not read (verify refuses it)"; else ko "kafka: symlinked read (rc=$rc)"; fi
t="$tmp/k4"; mkdir -p "$t"; newkaf "$t"; mkdir "$t/w"
python3 -I "$root/scripts/kafka_conf.py" write "$root/kafka/conf/values.yaml" "$t/w" >/dev/null 2>&1; rc=$?; good=1
for f in server.dev.properties server.broker.properties server.controller.properties client-admin.properties; do cmp -s "$t/w/$f" "$kafm/kafka/conf/$f" || good=0; done
if [[ $rc == 0 && $good == 1 ]] && python3 -I "$root/scripts/kafka_conf.py" verify "$root" 2>&1 | tail -1 | grep -q 'kafka_conf: ok'; then ok "kafka: a normal run is byte-identical to the shipped files and verify is ok"; else ko "kafka: normal run differs"; fi
t="$tmp/k5"; mkdir -p "$t"; kaf_wfile "$t" "$KAF_L" '    if False:'
if [[ $rc == 0 ]]; then ok "kafka: mutation (no symlink check) is no longer refused: RED"; else ko "kafka: mutation of the symlink check stayed green"; fi
t="$tmp/k6"; mkdir -p "$t"; kaf_pdir "$t" "$KAF_P" '    if False:'
if [[ $rc == 0 ]]; then ok "kafka: mutation (no inside-root check) is no longer refused (pin writes outside): RED"; else ko "kafka: mutation of the root check stayed green"; fi
t="$tmp/k7"; mkdir -p "$t"; kaf_rfile "$t" "$KAF_L" '    if False:'
if ! grep -q 'it is a symlink' "$t/o"; then ok "kafka: mutation (no symlink check) reads through the link: RED"; else ko "kafka: mutation of the read check stayed green"; fi

echo "generator-symlink: $n cases, $((fail ? 1 : 0)) failed"
exit "$fail"
