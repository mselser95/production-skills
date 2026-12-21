#!/usr/bin/env bash
: "${here?}" "${tmp?}"  # the contract: shared variables the entry (selftest.sh) assigns; a typo or a lost part fails here, and the linter sees them as assigned
# selftest.d/g29.sh -- group g29 of ../selftest.sh, sourced by it in file order (never run alone).
if own g29; then
# ---- 29: provenance (p343): every row says what produced it (repo commit, grader digests, skill tree, host CLI, model, prereg, harness version),
# never a home path or an environment value; report.py refuses mixed grader digests; regrade.py stamps the new digest and keeps the old one.
# Each guard also runs on a MUTANT copy of the code (RED asserted, the mutation asserted applied). The CLI is a fake `claude` on PATH.
S29="$tmp/s29"; mkdir -p "$S29/bin" "$S29/home"
cat >"$S29/bin/claude" <<'FAKE'
#!/usr/bin/env bash
echo x >>"$(dirname "$0")/../calls"
echo "7.7.7 (Fake Claude Code)"
exit "${FAKE_CLAUDE_RC:-0}"
FAKE
chmod +x "$S29/bin/claude"
s29copy() { # <name> -> a copy of the harness lib + report.py under $S29/<name> (mutants edit the copy only)
  rm -rf "${S29:?}/$1"; mkdir -p "$S29/$1"; cp -R "$here/lib" "$S29/$1/lib"; cp "$here/report.py" "$S29/$1/report.py"; echo "$S29/$1"
}
s29mut() { # <root> <file> <old> <new>: ONE exact replacement; non-zero when it does not apply exactly once
  python3 -I -B - "$1/$2" "$3" "$4" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
PY
}
t29="$(mktask "$S29/c" prod-review t-prov heldout good)"
printf -- '---\nname: x\n---\n' >"$S29/home/prereg.yaml"
FAKE_CLAUDE_CALLS="$S29/calls"; : >"$FAKE_CLAUDE_CALLS"
secret29="sk-ant-selftest-0123456789abcdef"

# 29a: a stub-host run.sh row carries the whole provenance block, with the prereg path cut to its base name
cell "$S29/a.jsonl" "$t29" skill solve EVAL_PREREG="$S29/home/prereg.yaml" ANTHROPIC_API_KEY="$secret29"
python3 -I -B - "$S29/a.jsonl" "$here/lib" <<'PY' && ok=0 || ok=1
import json, os, sys
sys.path.insert(0, sys.argv[2])
import prereg
r = json.loads(open(sys.argv[1]).readline())
p = r.get("provenance") or {}
need = ("harness_version", "repo_commit", "repo_dirty", "grader_digests", "grader_digest", "skill_tree", "host_cli", "model_requested", "prereg")
bad = [k for k in need if k not in p]
if not (len(p.get("repo_commit", "")) == 40 and isinstance(p.get("repo_dirty"), bool) and len(p.get("grader_digest", "")) == 64
        and p.get("grader_digests") and p["host_cli"] == {"name": "stub", "version": "stub"} and len(p.get("skill_tree") or "") >= 12
        and p["prereg"]["path"] == "prereg.yaml" and p["prereg"]["sha256"] == prereg.sha256(os.path.join(os.path.dirname(sys.argv[1]), "home", "prereg.yaml"))):
    bad.append("values: %r" % (p,))
sys.exit(1 if bad else 0)
PY
note "29a run.sh row: provenance has repo commit+dirty, grader digests, skill tree, host CLI, model, prereg (path = base name, digest), harness version" $ok "row: $(cut -c1-600 "$S29/a.jsonl")"
# an arm without a skill (bare) has no skill tree
cell "$S29/ab.jsonl" "$t29" bare solve
ok=1; [[ "$(python3 -I -B -c 'import json,sys;print(json.loads(open(sys.argv[1]).readline())["provenance"]["skill_tree"])' "$S29/ab.jsonl")" == None ]] && ok=0
note "29a2 run.sh row of the bare arm: provenance.skill_tree is null" $ok "row: $(cut -c1-400 "$S29/ab.jsonl")"

# 29b: the host CLI name+version come from `<cli> --version`, run ONCE per run by the driver (provenance.py capture into EVAL_PROV_CACHE); a cell only
# reads it (3 cells, 1 CLI call) and a cell with no cache never executes the CLI (version "unknown")
: >"$S29/cache.json"; : >"$FAKE_CLAUDE_CALLS"
PATH="$S29/bin:$PATH" python3 -I -B "$here/lib/provenance.py" capture "$S29/cache.json" claude
for _ in 1 2 3; do
  PATH="$S29/bin:$PATH" EVAL_PROV_CACHE="$S29/cache.json" python3 -I -B "$here/lib/provenance.py" cell --repo "$here/../.." --task-dir "$t29" --host claude --arm skill --model claude-test-1 >"$S29/b.json" 2>/dev/null
done
PATH="$S29/bin:$PATH" python3 -I -B "$here/lib/provenance.py" cell --repo "$here/../.." --task-dir "$t29" --host claude --arm skill >"$S29/b0.json" 2>/dev/null
ok=1; [[ "$(python3 -I -B -c 'import json,sys;p=json.load(open(sys.argv[1]));print(p["host_cli"]["name"],p["host_cli"]["version"],p["model_requested"])' "$S29/b.json")" == "claude 7.7.7 claude-test-1" \
  && "$(python3 -I -B -c 'import json,sys;print(json.load(open(sys.argv[1]))["host_cli"]["version"])' "$S29/b0.json")" == unknown && "$(grep -c . "$FAKE_CLAUDE_CALLS")" == 1 ]] && ok=0
note "29b provenance: host CLI name+version read from the fake CLI once per run (capture 1 call, 3 cells + a cache-less cell add none), model requested recorded" $ok "$(cut -c1-300 "$S29/b.json") calls=$(grep -c . "$FAKE_CLAUDE_CALLS")"

# 29c: the model the CLI reports (modelUsage of the JSON output) lands in the row as provenance.model_used
printf '%s' '{"type":"result","subtype":"success","is_error":false,"result":"ans","usage":{"input_tokens":3,"output_tokens":4},"total_cost_usd":0.01,"modelUsage":{"claude-real-9":{"inputTokens":3}}}' >"$S29/cli.json"
python3 -I -B "$here/lib/parse_claude.py" "$S29/cli.json" "$S29/cli.out" "$S29/cli.usage.json" >/dev/null 2>&1
python3 -I -B "$here/lib/row.py" --task-json "$t29/task.json" --task-id t-prov --skill prod-review --arm skill --host claude --model claude-test-1 --rep 1 --exit 0 --grade-exit 0 \
  --usage-file "$S29/cli.usage.json" --provenance-json "$(cat "$S29/b.json")" --out "$S29/c.jsonl" >/dev/null 2>&1
ok=1; [[ "$(python3 -I -B -c 'import json,sys;p=json.loads(open(sys.argv[1]).readline())["provenance"];print(p["model_requested"],p["model_used"])' "$S29/c.jsonl" 2>&1)" == "claude-test-1 claude-real-9" ]] && ok=0
note "29c the model the CLI's JSON reports is recorded as provenance.model_used next to the model requested" $ok "row: $(cut -c1-300 "$S29/c.jsonl" 2>&1) usage: $(cat "$S29/cli.usage.json" 2>&1)"

# 29d: nothing under the home and no environment value in the provenance, and each defence is proven on a mutant that records them
leak29() { # <lib dir> -> the provenance text; HOME is under the suite root, the prereg file sits in it, a credential-named variable holds a secret
  env HOME="$S29/home" ANTHROPIC_API_KEY="$secret29" PATH="$S29/bin:$PATH" EVAL_PROV_CACHE="$S29/cache.json" \
    python3 -I -B "$1/provenance.py" cell --repo "$here/../.." --task-dir "$t29" --host claude --arm skill --model m --prereg "$S29/home/prereg.yaml" 2>/dev/null
}
clean29() { local t="$1"; [[ -n "$t" && "$t" != *"$S29/home"* && "$t" != *"$HOME"* && "$t" != *"~/"* && "$t" != *"$secret29"* && "$t" == *'"path": "prereg.yaml"'* ]]; }
t="$(leak29 "$here/lib")"; ok=1; clean29 "$t" && ok=0
note "29d provenance: no home path and no environment value in the block (the prereg path is the base name)" $ok "$t"
M="$(s29copy m1)"; s29mut "$M" lib/provenance.py '    return os.path.basename(path) if r.startswith("..") else r' '    return path'; ma=$?
t="$(leak29 "$M/lib")"; if (( ma == 0 )) && ! clean29 "$t"; then r=0; else r=1; fi
note "29d-m1 mutant: a path kept absolute is RED (the home path shows)" $r "mutation rc=$ma got: $t"
M="$(s29copy m2)"; s29mut "$M" lib/provenance.py '    return os.path.basename(path) if r.startswith("..") else r' '    return path'; ma=$?
s29mut "$M" lib/provenance.py '    home = os.environ.get("HOME", "")' '    return text'; mb=$?
t="$(leak29 "$M/lib")"; if (( ma == 0 && mb == 0 )) && [[ "$t" == *"$S29/home"* ]] && ! clean29 "$t"; then r=0; else r=1; fi
note "29d-m2 mutant: recording \$HOME (no scrub, absolute path) is RED" $r "mutation rc=$ma/$mb got: $t"
M="$(s29copy m3)"; s29mut "$M" lib/provenance.py '    home = os.environ.get("HOME", "")' '    return text'; ma=$?
s29mut "$M" lib/provenance.py '"model_requested": a.get("model") or None}' '"model_requested": a.get("model") or None, "k": os.environ.get("ANTHROPIC_API_KEY")}'; mb=$?
t="$(leak29 "$M/lib")"; if (( ma == 0 && mb == 0 )) && [[ "$t" == *"$secret29"* ]] && ! clean29 "$t"; then r=0; else r=1; fi
note "29d-m3 mutant: recording an environment value (no scrub) is RED" $r "mutation rc=$ma/$mb got: $(printf '%s' "$t" | head -c 200)"

# 29e: report.py prints the provenance summary first and REFUSES rows of one task graded by different graders unless --allow-mixed
python3 -I -B - "$S29" <<'PY'
import json, sys
d = sys.argv[1]
def row(arm, rep, gd):
    return {"task": "t-prov", "skill": "prod-review", "split": "heldout", "kind": "seeded", "language": "go", "arm": arm, "host": "stub", "model": None, "rep": rep,
            "pass": True, "metrics": {"found": 1}, "tokens_in": 1, "tokens_out": 1, "cost_usd": 0.0, "duration_s": 1.0, "exit": 0, "timed_out": False, "sandbox": "n/a",
            "provenance": {"harness_version": 1, "repo_commit": "a" * 40, "repo_dirty": False, "grader_digest": gd, "grader_digests": {}, "skill_tree": "b" * 16,
                           "host_cli": {"name": "stub", "version": "stub"}, "model_requested": None}}
for name, a, b in (("same", "1" * 64, "1" * 64), ("mixed", "1" * 64, "2" * 64)):
    with open("%s/%s.jsonl" % (d, name), "w") as f:
        for arm, gd in (("skill", a), ("bare", b)):
            f.write(json.dumps(row(arm, 1, gd), sort_keys=True) + "\n")
PY
rep29() { python3 -I -B "$1/report.py" "$2" "${@:3}" 2>"$S29/rep.err"; }
o="$(rep29 "$here" "$S29/same.jsonl")"; rc1=$?
ok=1; [[ $rc1 -eq 0 && "$(head -n 1 <<<"$o")" == "provenance: 2 of 2 row(s) carry it" && "$o" == *"graders:       111111111111"* ]] && ok=0
note "29e report.py: the provenance summary is the top of the output; one grader digest per task aggregates" $ok "rc=$rc1 head: $(head -n 4 <<<"$o")"
o="$(rep29 "$here" "$S29/mixed.jsonl")"; rc2=$?; e="$(cat "$S29/rep.err")"
ok=1; [[ $rc2 -eq 3 && "$e" == *"MIXED GRADERS"* ]] && ok=0
note "29e2 report.py: rows of one task with different grader digests are REFUSED (exit 3)" $ok "rc=$rc2 err: $e"
o="$(rep29 "$here" "$S29/mixed.jsonl" --allow-mixed)"; rc3=$?
ok=1; [[ $rc3 -eq 0 && "$o" == *"WARNING: MIXED GRADERS"* ]] && ok=0
note "29e3 report.py --allow-mixed aggregates them with a warning at the top" $ok "rc=$rc3 $(head -n 12 <<<"$o" | tail -n 2)"
M="$(s29copy m4)"; s29mut "$M" report.py 'mixed = sorted(k for k, v in per.items() if len(v) > 1)' 'mixed = sorted(k for k, v in per.items() if len(v) > 99)'; ma=$?
o="$(rep29 "$M" "$S29/mixed.jsonl")"; rc4=$?
if (( ma == 0 )) && [[ $rc4 -eq 0 ]]; then r=0; else r=1; fi
note "29e-m mutant: a mixed-grader check that never fires is RED (the mixed file is aggregated, exit 0)" $r "mutation rc=$ma rc=$rc4"

# 29f: regrade.py stamps the CURRENT grader digest and keeps the digest the row was graded with in regraded_from
rw29="$(REF_OUT="ANS-P" mktask "$S29/rc" prod-review t-rg heldout jsonobj)"
printf '#!/usr/bin/env bash\ngrep -q ANS-P "$2" && echo "{\\"found\\":1,\\"behaviour_pass\\":true,\\"format_pass\\":true}"\n' >"$rw29/grade.sh"
cell "$S29/f.jsonl" "$rw29" skill solve
printf '#!/usr/bin/env bash\n# v2\ngrep -q ANS-P "$2" && echo "{\\"found\\":1,\\"behaviour_pass\\":true,\\"format_pass\\":true}"\n' >"$rw29/grade.sh"
REGRADE_CORPUS="$S29/rc" python3 -I -B "$here/regrade.py" "$S29/f.jsonl" "$S29/f2.jsonl" >/dev/null 2>&1
want29="$(python3 -I -B "$here/lib/provenance.py" grader "$S29/rc" prod-review/t-rg)"
python3 -I -B - "$S29/f.jsonl" "$S29/f2.jsonl" "$want29" <<'PY' && ok=0 || ok=1
import json, sys
a, b = (json.loads(open(p).readline()) for p in sys.argv[1:3])
old, new = a["provenance"]["grader_digest"], b["provenance"]["grader_digest"]
sys.exit(0 if (b.get("regraded_from") == old and new == sys.argv[3] and new != old and b["provenance"].get("regraded") is True
               and b["provenance"]["repo_commit"] == a["provenance"]["repo_commit"]) else 1)
PY
note "29f regrade.py: the re-graded row carries the new grader digest and the original one in regraded_from" $ok "old: $(cut -c1-200 "$S29/f.jsonl") new: $(cut -c1-300 "$S29/f2.jsonl" 2>&1)"
rm -rf "$S29"
fi
