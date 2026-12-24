#!/usr/bin/env bash
# generator-symlink-selftest.sh -- CWE-59: gen-sqs.py (broker-sqs) and kafka_conf.py (broker-kafka) never write
# or read through a symlink that leaves the root. Cases per generator: a symlinked output file is refused and the
# outside target is unchanged; a symlinked parent directory is refused likewise; a normal run is byte-identical to
# the shipped files; and one mutation per check (parent-inside-root, destination-not-a-symlink, and for kafka the
# read side) turns the refusal case RED on a COPY of the generator.
# Reads are guarded too: a symlinked queues.yaml, values.yaml, image.lock or listdir directory is refused, and a kafka
# refusal exits 1 with one line and no traceback (one mutation per check). The check-then-write race is an accepted
# residual (same-uid concurrent process; ADR-0007, proposed).
# A FIFO or a directory where a file is expected is refused before any open (no hang, no traceback); one mutation per
# generator removes the S_ISREG check and must hang or trace back. Hard links to outside files are an accepted residual.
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
SQS_P='if parent != top and not parent.startswith(top + os.sep):'; SQS_L=$'if os.path.islink(dest):\n        raise OSError("refusing %s: it is a symlink" % rel)\n    try:\n        mode = os.lstat(dest).st_mode'
SQS_LN=$'try:\n        mode = os.stat(dest).st_mode'
t="$tmp/s1"; mkdir -p "$t"; sqs_file "$t"
if [[ $rc == 1 && $(<"$t/out/target") == OUTSIDE ]] && grep -q 'symlink' "$t/err"; then ok "sqs: a symlinked output file is refused, the target is unchanged"; else ko "sqs: symlinked output file (rc=$rc)"; fi
t="$tmp/s2"; mkdir -p "$t"; sqs_dir "$t"
if [[ $rc == 1 && ! -e "$t/out/queues.auto.tfvars.json" ]] && grep -q 'outside the root' "$t/err"; then ok "sqs: a symlinked parent directory is refused, nothing is written outside"; else ko "sqs: symlinked parent dir (rc=$rc)"; fi
t="$tmp/s3"; mkdir -p "$t"; newsqs "$t"; python3 -I "$t/gen.py" --root "$root" >/dev/null 2>&1; rc=$?
if [[ $rc == 0 ]] && cmp -s "$root/elasticmq.conf" "$sqsm/sqs/elasticmq.conf" && cmp -s "$root/terraform/queues.auto.tfvars.json" "$sqsm/sqs/terraform/queues.auto.tfvars.json"; then ok "sqs: a normal run is byte-identical to the shipped files"; else ko "sqs: normal run differs"; fi
t="$tmp/s4"; mkdir -p "$t"; sqs_file "$t" "$SQS_L" "$SQS_LN"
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
KAF_P='    if parent != top and not parent.startswith(top + os.sep):'; KAF_L=$'    if os.path.islink(dest):\n        raise UnsafePath(f"refusing {rel}: it is a symlink")\n    try:\n        mode = os.lstat(dest).st_mode'
KAF_LN=$'    try:\n        mode = os.stat(dest).st_mode'
t="$tmp/k1"; mkdir -p "$t"; kaf_wfile "$t"
if [[ $rc != 0 && $(<"$t/out/target") == OUTSIDE ]] && grep -q 'symlink' "$t/err"; then ok "kafka: a symlinked output file is refused, the target is unchanged"; else ko "kafka: symlinked output file (rc=$rc)"; fi
t="$tmp/k2"; mkdir -p "$t"; kaf_pdir "$t"
if [[ $rc != 0 ]] && cmp -s "$t/out/scripts/kafka_conf.py" "$t/out/orig" && grep -q 'outside the root' "$t/err"; then ok "kafka: a symlinked parent directory is refused, the outside file is unchanged"; else ko "kafka: symlinked parent dir (rc=$rc)"; fi
t="$tmp/k3"; mkdir -p "$t"; kaf_rfile "$t"
if [[ $rc != 0 ]] && grep -q 'FAIL PINNED-FILES: refusing kafka/bootstrap/init.sh: it is a symlink' "$t/o"; then ok "kafka: a symlinked pinned file is not read (verify refuses it)"; else ko "kafka: symlinked read (rc=$rc)"; fi
t="$tmp/k4"; mkdir -p "$t"; newkaf "$t"; mkdir "$t/w"
python3 -I "$root/scripts/kafka_conf.py" write "$root/kafka/conf/values.yaml" "$t/w" >/dev/null 2>&1; rc=$?; good=1
for f in server.dev.properties server.broker.properties server.controller.properties client-admin.properties; do cmp -s "$t/w/$f" "$kafm/kafka/conf/$f" || good=0; done
kv=""; [[ $rc == 0 && $good == 1 ]] && kv=$(python3 -I "$root/scripts/kafka_conf.py" verify "$root" 2>&1 | tail -1)
if [[ $rc == 0 && $good == 1 && $kv == *'kafka_conf: ok'* ]]; then ok "kafka: a normal run is byte-identical to the shipped files and verify is ok"; else ko "kafka: normal run differs"; fi
t="$tmp/k5"; mkdir -p "$t"; kaf_wfile "$t" "$KAF_L" "$KAF_LN"
if [[ $rc == 0 ]]; then ok "kafka: mutation (no symlink check) is no longer refused: RED"; else ko "kafka: mutation of the symlink check stayed green"; fi
t="$tmp/k6"; mkdir -p "$t"; kaf_pdir "$t" "$KAF_P" '    if False:'
if [[ $rc == 0 ]]; then ok "kafka: mutation (no inside-root check) is no longer refused (pin writes outside): RED"; else ko "kafka: mutation of the root check stayed green"; fi
t="$tmp/k7"; mkdir -p "$t"; kaf_rfile "$t" "$KAF_L" "$KAF_LN"
if ! grep -q 'it is a symlink' "$t/o"; then ok "kafka: mutation (no symlink check) reads through the link: RED"; else ko "kafka: mutation of the read check stayed green"; fi

# ---- reads (sqs): a symlinked queues.yaml pointing outside is refused ----
sqs_read() {
  newsqs "$1"; [[ -z ${2:-} ]] || edit "$1/gen.py" "$2" "$3"
  cp "$root/queues.yaml" "$1/out/queues.yaml"; rm "$root/queues.yaml"; ln -s "$1/out/queues.yaml" "$root/queues.yaml"
  python3 -I "$1/gen.py" --root "$root" >/dev/null 2>"$1/err"; rc=$?
}
t="$tmp/s6"; mkdir -p "$t"; sqs_read "$t"
if [[ $rc == 1 ]] && grep -q 'queues.yaml: it is a symlink' "$t/err"; then ok "sqs: a symlinked queues.yaml is refused (read side)"; else ko "sqs: symlinked queues.yaml (rc=$rc)"; fi
t="$tmp/s7"; mkdir -p "$t"; sqs_read "$t" 'open(safe_dest(root, "queues.yaml")' 'open(os.path.join(root, "queues.yaml")'
if [[ $rc == 0 ]]; then ok "sqs: mutation (unguarded queues.yaml read) is no longer refused: RED"; else ko "sqs: mutation of the queues.yaml read stayed green"; fi

# ---- reads (kafka): symlinked values.yaml / image.lock / listdir dir, and a clean exit on a refusal ----
kaf_read() { # $1 = dir, $2 = what (values|lock|dir), then optional old/new mutation of the generator copy
  newkaf "$1"; [[ -z ${3:-} ]] || edit "$root/scripts/kafka_conf.py" "$3" "$4"
  case "$2" in
    values) rel=kafka/conf/values.yaml ;; lock) rel=kafka/image.lock ;; dir) rel=kafka/bootstrap ;;
  esac
  cp -R "$root/$rel" "$1/out/x"; rm -rf "${root:?}/$rel"; ln -s "$1/out/x" "$root/$rel"
  python3 -I "$root/scripts/kafka_conf.py" verify "$root" >"$1/o" 2>&1; rc=$?
}
t="$tmp/k8"; mkdir -p "$t"; kaf_read "$t" values
if [[ $rc != 0 ]] && grep -q 'CONF-LOAD: refusing kafka/conf/values.yaml: it is a symlink' "$t/o"; then ok "kafka: a symlinked values.yaml is refused"; else ko "kafka: symlinked values.yaml (rc=$rc)"; fi
t="$tmp/k9"; mkdir -p "$t"; kaf_read "$t" lock
if [[ $rc != 0 ]] && grep -q 'COMPOSE: refusing kafka/image.lock: it is a symlink' "$t/o"; then ok "kafka: a symlinked image.lock is refused"; else ko "kafka: symlinked image.lock (rc=$rc)"; fi
t="$tmp/k10"; mkdir -p "$t"; kaf_read "$t" dir
if [[ $rc != 0 ]] && grep -q 'MOUNT: refusing kafka/bootstrap: it is a symlink' "$t/o"; then ok "kafka: a symlinked listdir directory is refused"; else ko "kafka: symlinked listdir dir (rc=$rc)"; fi
t="$tmp/k11"; mkdir -p "$t"; kaf_wfile "$t"
if [[ $rc == 1 ]] && ! grep -q 'Traceback' "$t/err" && grep -q '^kafka_conf: refusing' "$t/err"; then ok "kafka: a refusal exits 1 with one clean line and no traceback"; else ko "kafka: refusal not clean (rc=$rc)"; fi
t="$tmp/k12"; mkdir -p "$t"; kaf_read "$t" values '    data = yaml.load(_read(root, rel), Loader=Strict)' '    data = yaml.load(open(os.path.join(root, rel)).read(), Loader=Strict)'
if ! grep -q 'refusing kafka/conf/values.yaml' "$t/o"; then ok "kafka: mutation (unguarded values.yaml read) reads through the link: RED"; else ko "kafka: mutation of the values read stayed green"; fi
t="$tmp/k13"; mkdir -p "$t"; kaf_read "$t" lock '        lock_text = _read(root, "kafka/image.lock")' '        lock_text = open(os.path.join(root, "kafka/image.lock")).read()'
if ! grep -q 'refusing kafka/image.lock' "$t/o"; then ok "kafka: mutation (unguarded image.lock read) reads through the link: RED"; else ko "kafka: mutation of the image.lock read stayed green"; fi
t="$tmp/k14"; mkdir -p "$t"; kaf_read "$t" dir 'os.listdir(_safe(root, f"kafka/{rel}", want_dir=True))' 'os.listdir(f"{root}/kafka/{rel}")'
if ! grep -q 'MOUNT: refusing' "$t/o"; then ok "kafka: mutation (unguarded listdir) lists through the link: RED"; else ko "kafka: mutation of the listdir check stayed green"; fi
t="$tmp/k15"; mkdir -p "$t"; kaf_wfile "$t" $'    except UnsafePath as e:\n        print(f"kafka_conf:' $'    except ZeroDivisionError as e:\n        print(f"kafka_conf:'
if grep -q 'Traceback' "$t/err"; then ok "kafka: mutation (no CLI catch) leaves a traceback: RED"; else ko "kafka: mutation of the CLI catch stayed green"; fi

# ---- non-regular inputs: a FIFO (every read would hang) or a directory (a read would raise) where a file is expected ----
# Each run is under `timeout 60` (NR_BOUND=15 only for the two hanging-mutant runs): rc 124 is a hang. A clean refusal = nonzero rc, not 124, no traceback, a `refusing` line.
command -v timeout >/dev/null || { echo "generator-symlink: timeout is required"; exit 2; }
nr() { # $1 = dir, $2 = sqs|kaf, $3 = rel path, $4 = fifo|dir, then optional old/new mutation of the generator copy
  if [[ $2 == sqs ]]; then newsqs "$1"; [[ -z ${5:-} ]] || edit "$1/gen.py" "$5" "$6"
  else newkaf "$1"; [[ -z ${5:-} ]] || edit "$root/scripts/kafka_conf.py" "$5" "$6"; fi
  rm -rf "${root:?}/$3"; mkdir -p "$(dirname "$root/$3")"
  if [[ $4 == fifo ]]; then mkfifo "$root/$3"; else mkdir "$root/$3"; fi
  if [[ $2 == sqs ]]; then timeout "${NR_BOUND:-60}" python3 -I "$1/gen.py" --root "$root" >"$1/o" 2>&1 </dev/null; rc=$?
  else timeout "${NR_BOUND:-60}" python3 -I "$root/scripts/kafka_conf.py" verify "$root" >"$1/o" 2>&1 </dev/null; rc=$?; fi
}
nr_clean() { [[ $rc != 0 && $rc != 124 ]] && ! grep -q Traceback "$1/o" && grep -q 'refusing' "$1/o"; }
i=0
for spec in "sqs queues.yaml" "sqs elasticmq.conf" "sqs terraform/queues.auto.tfvars.json" "kaf kafka/image.lock" "kaf kafka/conf/values.yaml"; do
  read -r g rel <<<"$spec"
  for kind in fifo dir; do
    i=$((i + 1)); t="$tmp/n$i"; mkdir -p "$t"; nr "$t" "$g" "$rel" "$kind"
    if nr_clean "$t"; then ok "$g: a $kind as $rel is refused cleanly (no hang, no traceback)"; else ko "$g: a $kind as $rel (rc=$rc)"; fi
  done
done
NR_S='    if not stat.S_ISREG(mode):  # a FIFO would hang a read, a directory would raise'
NR_K='    if not (stat.S_ISDIR(mode) if want_dir else stat.S_ISREG(mode)):'
t="$tmp/m1"; mkdir -p "$t"; NR_BOUND=15 nr "$t" sqs queues.yaml fifo "$NR_S" '    if False:'
if [[ $rc == 124 ]] || grep -q Traceback "$t/o"; then ok "sqs: mutation (no S_ISREG check) hangs on a FIFO: RED"; else ko "sqs: mutation of the S_ISREG check stayed green (rc=$rc)"; fi
t="$tmp/m2"; mkdir -p "$t"; NR_BOUND=15 nr "$t" kaf kafka/image.lock fifo "$NR_K" '    if False:'
if [[ $rc == 124 ]] || grep -q Traceback "$t/o"; then ok "kafka: mutation (no S_ISREG check) hangs on a FIFO: RED"; else ko "kafka: mutation of the S_ISREG check stayed green (rc=$rc)"; fi

echo "generator-symlink: $n cases, $((fail ? 1 : 0)) failed"
exit "$fail"
