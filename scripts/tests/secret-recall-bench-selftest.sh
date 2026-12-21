#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# secret-recall-bench-selftest.sh -- benchmarks/secret-recall: gen.py is deterministic and labels every file, a perfect fake
# scanner scores recall 1 and no false positive, a fake that misses ONE class scores recall < 1 on exactly that class, a fake that
# flags decoys is reported, a scanner that errors is counted apart, and three mutations of run.py's scoring each turn the
# perfect-scanner check RED. No secret-shaped literal is committed: gen.py builds every value at run time from the seed.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
B="$here/../../benchmarks/secret-recall"
T="$(mktemp -d "${TMPDIR:-/tmp}/secret-recall-bench.XXXXXX")"; trap 'rm -rf "$T"' EXIT
n=0; fail=0
check() { n=$((n+1)); if [[ "$2" != 0 ]]; then echo "FAIL: $1" >&2; fail=$((fail+1)); fi; }

python3 -I -B "$B/gen.py" seed-a "$T/a" >/dev/null; python3 -I -B "$B/gen.py" seed-a "$T/a2" >/dev/null; python3 -I -B "$B/gen.py" seed-b "$T/b" >/dev/null
diff -r "$T/a" "$T/a2" >/dev/null 2>&1; check "same seed gives a byte-identical corpus" $?
! diff -r "$T/a" "$T/b" >/dev/null 2>&1; check "another seed gives a different corpus" $?
python3 -I - "$T/a" <<'PY'; check "every manifest row exists, is leak|decoy, and each leak class has >= 8 files" $?
import json, os, sys, collections
d = sys.argv[1]; m = json.load(open(d + "/manifest.json"))["files"]
c = collections.Counter(r["class"] for r in m if r["label"] == "leak")
ok = all(os.path.isfile(os.path.join(d, r["path"])) and r["label"] in ("leak", "decoy") for r in m) and min(c.values()) >= 8
want = {"url_userinfo_user", "url_userinfo_nouser", "query_secret", "hex64_env", "hex64_json", "hex64_yaml", "hex64_toml", "hex64_k8s",
        "hex64_docker", "hex64_shell", "b64_aws", "doc_pdf", "doc_docx", "doc_pptx", "unusual_env_name",
        "crlf_env", "crlf_yaml", "yaml_block_scalar", "k8s_pair_two_line", "k8s_pair_json", "k8s_pair_comment", "bool_word_line",
        "key_after_const_hex", "key_between_decoys", "sha256_prefixed_value", "sk_names", "x_signer_header", "hex128_private_key"}
sys.exit(0 if ok and want <= set(c) else 1)
PY

# fake scanners: exit 1 = flagged. The path says the label and class (gen.py layout).
cat > "$T/perfect.sh" <<'FK'
#!/bin/sh
case "$1" in */leak/*) exit 1;; *) exit 0;; esac
FK
cat > "$T/missjson.sh" <<'FK'
#!/bin/sh
case "$1" in */leak/hex64_json/*) exit 0;; */leak/*) exit 1;; *) exit 0;; esac
FK
cat > "$T/flagall.sh" <<'FK'
#!/bin/sh
exit 1
FK
cat > "$T/broken.sh" <<'FK'
#!/bin/sh
exit 2
FK
# stat CLASS FIELD JSON -> the number
stat() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[3]))[sys.argv[1]][sys.argv[2]])' "$1" "$2" "$3"; }
runb() { python3 -I -B "${RUNPY:-$B/run.py}" "$T/a" "sh $1 {file}" --json "$2" > "$2.txt" 2>&1; }

runb "$T/perfect.sh" "$T/p.json"
ok=0; [[ "$(stat hex64_json rate "$T/p.json")" == 1.0 && "$(stat decoy_digest rate "$T/p.json")" == 0.0 ]] || ok=1; check "perfect scanner: recall 1 on a class, 0 false positives" "$ok"
python3 -I - "$T/p.json" <<'PY'; check "perfect scanner: every leak class recall 1, every decoy class 0" $?
import json, sys
r = json.load(open(sys.argv[1]))
sys.exit(0 if all(s["rate"] == (1.0 if s["label"] == "leak" else 0.0) and s["errors"] == 0 for s in r.values()) else 1)
PY
runb "$T/missjson.sh" "$T/m.json"
ok=0; [[ "$(stat hex64_json rate "$T/m.json")" == 0.0 && "$(stat hex64_env rate "$T/m.json")" == 1.0 ]] || ok=1; check "a scanner that misses one class: that class recall 0, a neighbour class still 1" "$ok"
grep -q 'hex64_json .* 0.000' "$T/m.json.txt"; check "the table shows the missed class with 0.000" $?
runb "$T/flagall.sh" "$T/f.json"
ok=0; [[ "$(stat decoy_commit flagged "$T/f.json")" == 8 && "$(stat decoy_lockfile rate "$T/f.json")" == 1.0 ]] || ok=1; check "a scanner that flags decoys: false positives reported per decoy class" "$ok"
grep -q 'decoy false positives 96/96' "$T/f.json.txt"; check "the table's overall line counts the decoy false positives" $?
runb "$T/broken.sh" "$T/e.json"
ok=0; [[ "$(stat hex64_env errors "$T/e.json")" == 8 && "$(stat hex64_env rate "$T/e.json")" == 0.0 && "$(stat decoy_txid flagged "$T/e.json")" == 0 ]] || ok=1; check "a scanner that errors: counted as errors, a miss on a leak, never a false positive" "$ok"
# every class gen.py labelled is SCORED and reported: in the json AND as a table row (a class dropped from scoring is invisible otherwise)
covers_all() { # JSON TXT
  python3 -I - "$T/a/manifest.json" "$1" "$2" <<'PY'
import json, sys
want = {r["class"] for r in json.load(open(sys.argv[1]))["files"]}
got = set(json.load(open(sys.argv[2])))
txt = open(sys.argv[3]).read()
new = {"crlf_env", "yaml_block_scalar", "k8s_pair_comment", "key_between_decoys", "x_signer_header", "hex128_private_key", "decoy_gl_sha"}
sys.exit(0 if want == got and all(c in txt.split() for c in want) and new <= want else 1)
PY
}
covers_all "$T/p.json" "$T/p.json.txt"; check "a new leak class is generated and its per-class score is in the json and the table" $?
grep -q 'x_signer_header .* 8 .* 1.000' "$T/p.json.txt"; check "the table row of a new class shows its recall" $?
rc=0; python3 -I -B "$B/run.py" "$T/a" "sh $T/perfect.sh" >/dev/null 2>&1 || rc=$?; ok=0; [[ $rc == 2 ]] || ok=1; check "a template without {file} is refused (rc 2)" "$ok"

# MUTATION of the scoring: each edit of run.py must turn the perfect-scanner check RED
perfect_ok() {
  runb "$T/perfect.sh" "$T/mm.json" && python3 -I - "$T/mm.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
sys.exit(0 if all(s["rate"] == (1.0 if s["label"] == "leak" else 0.0) for s in r.values()) else 1)
PY
}
mutate() { # NAME OLD NEW
  python3 -I - "$B/run.py" "$T/mut.py" "$2" "$3" <<'PY' || return 9
import sys
s = open(sys.argv[1]).read()
if s.count(sys.argv[3]) < 1: sys.exit(1)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  RUNPY="$T/mut.py" perfect_ok; local r=$?; [[ $r != 0 ]]
}
mutate m1 'verdicts[r["path"]] = "flag" if rc == 1' 'verdicts[r["path"]] = "flag" if rc != 0' >/dev/null  # equivalent for a 0/1 scanner: judged on the erroring one
RUNPY="$T/mut.py" runb "$T/broken.sh" "$T/m1.json"; [[ "$(stat hex64_env rate "$T/m1.json")" != 0.0 ]]; check "mutation: any non-zero exit counts as flagged -> RED (erroring scanner scores recall)" $?
mutate m2 '            s["flagged"] += 1' '            s["flagged"] += 0'; check "mutation: a flag is never counted -> RED" $?
mutate m3 's["rate"] = s["flagged"] / s["total"]' 's["rate"] = 1.0'; check "mutation: the rate ignores the count -> RED" $?
mutate m4 '    for r in rows:
        s = res.setdefault' '    for r in rows:
        if r["class"] == "x_signer_header": continue
        s = res.setdefault' >/dev/null
RUNPY="$T/mut.py" runb "$T/perfect.sh" "$T/m4.json" 2>/dev/null; m4rc=0; covers_all "$T/m4.json" "$T/m4.json.txt" || m4rc=$?; [[ $m4rc != 0 ]]; check "mutation: a class dropped from scoring -> RED (coverage check)" $?
RUNPY="$B/run.py" perfect_ok; check "the unmutated run.py passes the same check (the mutations are not vacuous)" $?

echo "$n ok, $fail failed"
[[ $fail == 0 ]]
