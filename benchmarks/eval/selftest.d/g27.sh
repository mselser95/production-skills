#!/usr/bin/env bash
: "${here?}" "${realhome?}" "${tmp?}" "${good?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
# selftest.d/g27.sh -- group g27 of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
if own g27; then
# ---- 27: the sabotaged arm, SPLIT, the three-arm order and the non-vacuity line; each check also runs on ONE mutant of the code it guards (RED asserted, mutation asserted applied)
S27="$tmp/s27"; mkdir -p "$S27"
s27root() { # <name> -> a copy of the harness (no corpus/results/selftest) under $S27/<name>/benchmarks/eval, so live.sh/run.sh resolve everything inside the copy
  local d="$S27/$1/benchmarks/eval" f; rm -rf "${S27:?}/$1"; mkdir -p "$d/corpus"
  for f in "$here"/*; do case "$(basename "$f")" in corpus|results|selftest.sh|selftest.d) ;; *) cp -R "$f" "$d/" ;; esac; done
  echo "$d"
}
s27mut() { # <root> <file> <old> <new>: replace ONE exact text; non-zero when it does not apply exactly once
  python3 -I -B - "$1/$2" "$3" "$4" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
PY
}
mkdir -p "$S27/skills/prod-review" "$S27/skills/zz-nosab" "$S27/shared"
echo "shared reference text" >"$S27/shared/ref.md"
printf -- '---\nname: prod-review\ndescription: >\n  Hard senior review.\n---\n## Real procedure\nDo the whole review.\n' >"$S27/skills/prod-review/SKILL.md"
ln -s ../../shared "$S27/skills/prod-review/references"
printf -- '---\nname: zz-nosab\n---\nx\n' >"$S27/skills/zz-nosab/SKILL.md"
# stub.sh leaves <cell>/stub-skills (a copy of the host's skill dir: what the HOST would load) and <cell>/stub-record.txt at fixed paths; the cell root is found under the TMPDIR given
chk_install() { # <eval-root>: sabotaged arm installs frontmatter + the committed sabotage text, no references, prompt asks for the skill; the skill arm still installs the real one
  local R="$1" t d="$S27/inst"; rm -rf "$d"; mkdir -p "$d"
  t="$(mktask "$d/c" prod-review t-inst heldout good)"
  mkdir -p "$d/t1" "$d/t2"
  inroot; env STUB_MODE=noop EVAL_KEEP=1 TMPDIR="$d/t1" EVAL_SKILLS_ROOT="$S27/skills" bash "$R/run.sh" --task "$t" --arm sabotaged --host stub --rep 1 --out "$d/sab.jsonl" >/dev/null 2>&1
  inroot; env STUB_MODE=noop EVAL_KEEP=1 TMPDIR="$d/t2" EVAL_SKILLS_ROOT="$S27/skills" bash "$R/run.sh" --task "$t" --arm skill --host stub --rep 1 --out "$d/skill.jsonl" >/dev/null 2>&1
  local hs hk rs; hs="$(find "$d/t1" -name stub-skills -type d | head -1)"; hk="$(find "$d/t2" -name stub-skills -type d | head -1)"; rs="$(find "$d/t1" -name stub-record.txt | head -1)"
  { printf -- '---\nname: prod-review\ndescription: >\n  Hard senior review.\n---\n'; cat "$here/sabotage/prod-review.md"; } >"$d/want.md"
  [[ "$(rowval "$d/sab.jsonl" arm)" == sabotaged ]] && cmp -s "$d/want.md" "$hs/prod-review/SKILL.md" \
    && [[ "$(find "$hs" \( -type f -o -type l \) | wc -l | tr -d ' ')" == 1 ]] \
    && grep -q 'Use the prod-review skill for this' "$rs" \
    && grep -q 'Do the whole review' "$hk/prod-review/SKILL.md" && ! grep -q 'Do the whole review' "$hs/prod-review/SKILL.md"
}
chk_build() { # <eval-root>: lib/sabotage.py is deterministic and keeps the frontmatter byte for byte
  local R="$1" d="$S27/build"; rm -rf "$d"; mkdir -p "$d"
  python3 -I -B "$R/lib/sabotage.py" "$S27/skills/prod-review" "$here/sabotage/prod-review.md" "$d/a" && python3 -I -B "$R/lib/sabotage.py" "$S27/skills/prod-review" "$here/sabotage/prod-review.md" "$d/b" \
    && cmp -s "$d/a/SKILL.md" "$d/b/SKILL.md" && [[ "$(head -n 5 "$d/a/SKILL.md")" == "$(head -n 5 "$S27/skills/prod-review/SKILL.md")" ]] && grep -q 'first changed file' "$d/a/SKILL.md"
}
chk_nosab() { # <eval-root>: a skill with no committed sabotage text is an error row, never the real skill under the other name
  local R="$1" d="$S27/nosab" t; rm -rf "$d"; mkdir -p "$d"; t="$(mktask "$d/c" zz-nosab t-nosab dev good)"
  mkdir -p "$d/t"; inroot; env STUB_MODE=noop EVAL_KEEP=1 TMPDIR="$d/t" EVAL_SKILLS_ROOT="$S27/skills" bash "$R/run.sh" --task "$t" --arm sabotaged --host stub --rep 1 --out "$d/r.jsonl" >/dev/null 2>&1
  [[ "$(rowval "$d/r.jsonl" pass)" == false && "$(rowval "$d/r.jsonl" error)" == *"sabotage/zz-nosab.md not found"* && -z "$(find "$d/t" -path '*stub-skills/zz-nosab*' | head -1)" ]]
}
chk_order() { # <eval-root>: the order holds all three arms exactly once, and is not one fixed order
  local R="$1" s o seen=""
  for s in 1 2 3 4 5 6 7 8; do
    o="$(python3 -I -B "$R/lib/armorder.py" "$s" prod-review/t x 1)"
    [[ "$(printf '%s\n' $o | sort | tr '\n' ' ')" == "bare sabotaged skill " ]] || return 1
    seen="$seen$(printf '%s\n' "$o" | tr ' ' '-')
"
  done
  [[ "$(printf '%s' "$seen" | grep . | sort -u | wc -l | tr -d ' ')" -ge 3 ]]
}
mkdir -p "$S27/lc"; mktask "$S27/lc" prod-review t-dev dev good >/dev/null; mktask "$S27/lc" prod-review t-held heldout good >/dev/null
chk_plan() { # <eval-root>: no EVAL_LIVE -> only the plan, with the split and the cell count (tasks x hosts x 3 x N)
  local R="$1" o; inroot
  o="$(env -u EVAL_LIVE EVAL_CORPUS="$S27/lc" EVAL_HOSTS="claude codex" N=5 SPLIT=heldout bash "$R/lib/live.sh" 2>&1)"
  [[ "$o" == *"split heldout, 1 task(s) x hosts [claude codex] x arms [skill bare sabotaged] x 5 rep(s) = 30 cell(s)"* ]]
}
chk_bad() { # <eval-root>: SPLIT=bogus -> exit 2 naming SPLIT, nothing run
  local R="$1" o rc; inroot
  o="$(env EVAL_LIVE=1 EVAL_CORPUS="$S27/lc" EVAL_RESULTS_DIR="$S27/badres" EVAL_HOSTS=stub N=1 SPLIT=bogus bash "$R/lib/live.sh" 2>&1)"; rc=$?
  [[ $rc -eq 2 && "$o" == *"SPLIT must be dev|heldout|all"* && -z "$(find "$S27/badres" -name '*.jsonl' 2>/dev/null | head -1)" ]]
}
chk_split() { # <eval-root>: SPLIT=heldout runs only the heldout task, all three arms
  local R="$1" res="$S27/splres" f; rm -rf "$res"; inroot
  env EVAL_LIVE=1 EVAL_CORPUS="$S27/lc" EVAL_RESULTS_DIR="$res" EVAL_SKILLS_ROOT="$S27/skills" EVAL_HOSTS=stub STUB_MODE=noop N=1 SPLIT=heldout HOME="$realhome" bash "$R/lib/live.sh" >/dev/null 2>&1
  f="$(find "$res" -name '*.jsonl' | head -1)"; [[ -n "$f" ]] || return 1
  python3 -I -B - "$f" <<'PY'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
sys.exit(0 if len(rows) == 3 and {r["task"] for r in rows} == {"t-held"} and {r["arm"] for r in rows} == {"skill", "bare", "sabotaged"} else 1)
PY
}
chk_nostub() { # <eval-root>: EVAL_LIVE=1 with the stub host on the REAL corpus, spelled any way (unset, trailing slash, ./corpus, a symlink), is refused (exit 2) before any cell; bounded, so a mutant that lets it run is killed
  local R="$1" o rc sp ln="$S27/corpus-link"; inroot; rm -f "$ln"; ln -s "$R/corpus" "$ln"
  for sp in "" "$R/corpus/" "./corpus" "$ln"; do
    if [[ -z "$sp" ]]; then
      o="$(cd "$R" && env -u EVAL_CORPUS EVAL_LIVE=1 EVAL_RESULTS_DIR="$S27/nsres" EVAL_SKILLS_ROOT="$S27/skills" EVAL_HOSTS=stub STUB_MODE=noop N=1 HOME="$realhome" timeout 3 bash "$R/lib/live.sh" 2>&1)"; rc=$?
    else
      o="$(cd "$R" && env EVAL_CORPUS="$sp" EVAL_LIVE=1 EVAL_RESULTS_DIR="$S27/nsres" EVAL_SKILLS_ROOT="$S27/skills" EVAL_HOSTS=stub STUB_MODE=noop N=1 HOME="$realhome" timeout 3 bash "$R/lib/live.sh" 2>&1)"; rc=$?
    fi
    [[ $rc -eq 2 && "$o" == *"stub host"* ]] || return 1
  done
}
S27M=""   # ONE mutated copy, reused by every mutant: each mutation is applied to one file and that file is restored from the real tree right after
s27case() { # <id> <what> <fn> [<file> <old> <new>]: GREEN on the real code; with a mutation, also RED on the reused copy (asserted applied)
  local id="$1" what="$2" fn="$3" g=1 red=1 applied=1
  "$fn" "$here" && g=0
  if [[ -n "${4:-}" ]]; then
    [[ -n "$S27M" ]] || S27M="$(s27root mut)"
    s27mut "$S27M" "$4" "$5" "$6" && applied=0
    if [[ $applied -eq 0 ]] && ! "$fn" "$S27M"; then red=0; fi
    cp "$here/$4" "$S27M/$4"
    if [[ $g -eq 0 && $applied -eq 0 && $red -eq 0 ]]; then ok=0; else ok=1; fi
    note "$id $what [mutant $4: applied=$([[ $applied -eq 0 ]] && echo yes || echo NO), RED=$([[ $red -eq 0 ]] && echo yes || echo NO)]" $ok "real-green=$([[ $g -eq 0 ]] && echo yes || echo NO) applied=$applied red=$red"
  else
    if [[ $g -eq 0 ]]; then ok=0; else ok=1; fi
    note "$id $what" $ok "failed on the real code"
  fi
}
s27case 27a "the sabotaged arm installs the real frontmatter + the committed sabotage text only (exact), no references/, the prompt asks for the skill; the skill arm keeps the real procedure" chk_install \
  run.sh '"$here/lib/sabotage.py" "$skills_root/$skill" "$here/sabotage/$skill.md" "$home/skills/$skill"' '"$here/lib/sabotage.py" "$skills_root/$skill" "$skills_root/$skill/SKILL.md" "$home/skills/$skill"'
s27case 27b "lib/sabotage.py is deterministic and keeps the frontmatter (name, description) byte for byte" chk_build \
  lib/sabotage.py 'lines[:end + 1]' 'lines[:1]'
s27case 27c "a skill with no committed sabotage text is an error row naming the file, never a silent real skill" chk_nosab \
  run.sh '[[ -f "$skills_root/$skill/SKILL.md" && -f "$here/sabotage/$skill.md" ]]' '[[ -f "$skills_root/$skill/SKILL.md" ]]'
s27case 27d "armorder.py orders all three arms exactly once, seeded, not one fixed order" chk_order \
  lib/armorder.py 'order = ["skill", "bare", "sabotaged"]' 'order = ["skill", "bare"]'
s27case 27e "live.sh plan names the split and the cell count (tasks x hosts x 3 arms x N) before any call" chk_plan \
  lib/live.sh '* 3 * n ))' '* 2 * n ))'
s27case 27f "SPLIT=bogus exits 2 naming SPLIT, runs nothing" chk_bad \
  lib/live.sh 'dev|heldout|all) ;;' 'dev|heldout|all|*) ;;'
s27case 27g "SPLIT=heldout runs only the heldout task, in all three arms" chk_split \
  lib/live.sh '== "$split" ]] || continue' '== "$split" ]] || true'
s27case 27r "EVAL_LIVE=1 with the stub host on the real corpus is refused (exit 2) before any cell" chk_nostub \
  lib/live.sh '"$(cd "$corpus" 2>/dev/null && pwd -P)" == "$(cd "$here/corpus" && pwd -P)" ]]' '"$corpus" == "$here/corpus" ]]'
# the report.py / sabotage-text cases run in ONE python process: report.py is exec'd from its source (mutants: the same source with ONE exact
# replacement, asserted applied), RESAMPLES lowered for speed (the verdict rules and intervals are the code's own), canned rows built in memory
S27R="$(python3 -I -B "$here/lib/s27battery.py" "$here" 2>&1)"
s27b() { # <id> <what>: one note per battery line "<id> <real green> <mutant applied> <mutant RED>"
  local l g a r; l="$(grep "^$1 " <<<"$S27R" | head -1)"; read -r _ g a r <<<"$l"
  ok=1; [[ "$g$a$r" == 111 ]] && ok=0
  note "$1 $2 [mutant applied+RED asserted]" $ok "real-green/applied/RED=$g/$a/$r battery: $S27R"
}
s27b 27h "report: a sabotaged arm that scores worse (5 paired tasks) is non-vacuous"
s27b 27i "report: a sabotaged arm equal to the skill is NOT non-vacuous"
s27b 27j "report: fewer than 5 paired tasks is insufficient, never non-vacuous"
s27b 27k "the sabotage text degrades the procedure only: keeps the schema fields, never forbids line numbers"
s27b 27k2 "the sabotage text never prescribes a verdict: its only sentence on the verdict is the task's own rule"
s27b 27l "report: a sabotaged arm BETTER than the skill is NOT non-vacuous"
s27b 27m "report: clean rows never decide non-vacuity (clean favouring the skill, seeded equal: still no verdict)"
s27b 27n "report: two languages of 3 tasks each are insufficient in each, never pooled to 6"
s27b 27o "report: two splits of 3 tasks each are insufficient in each, never pooled to 6"
s27b 27p "report: schema_error rows are counted and printed per arm"
s27b 27q "report: a schema_error rate over 20% on an arm prints a warning that the verdict may reflect format; none without schema errors"
# ---- 27x: the external-skills arm (ext-<label>, lib/extinstall.py): a third-party root is installed as SKILLS ONLY. Hooks, commands, scripts and symlinks
# are dropped and never run; the row carries arm ext-<label> and a skill_tree_sha that is the hash of the installed set (differs from the skill arm's).
X27="$tmp/x27"; rm -rf "$X27"; mkdir -p "$X27/root/skills/alpha/references" "$X27/root/skills/alpha/hooks" "$X27/root/skills/alpha/scripts" "$X27/root/hooks" "$X27/root/commands"
printf -- '---\nname: alpha\ndescription: x\n---\nbody\n' >"$X27/root/skills/alpha/SKILL.md"
echo ref >"$X27/root/skills/alpha/references/r.md"
echo 'touch PWNED' >"$X27/root/skills/alpha/hooks/h.sh"; echo '{}' >"$X27/root/skills/alpha/hooks/hooks.json"; echo 'touch PWNED' >"$X27/root/skills/alpha/scripts/run.sh"; echo cmd >"$X27/root/commands/c.md"
echo secret >"$X27/outside.md"; ln -s "$X27/outside.md" "$X27/root/skills/alpha/link.md"; chmod +x "$X27/root/skills/alpha/scripts/run.sh"
x27check() { # <extinstall.py> -> failing ids ("" = all hold)
  local ex="$1" bad="" d="$X27/dest"; rm -rf "$d"; mkdir -p "$d"
  ( cd "$X27" && python3 -I -B "$ex" "$X27/root" "$d" >"$X27/ins.out" 2>&1 ) || bad="$bad install"
  [[ -f "$d/alpha/SKILL.md" && -f "$d/alpha/references/r.md" ]] || bad="$bad kept"
  [[ ! -e "$d/alpha/hooks" && ! -e "$d/alpha/scripts" && ! -e "$d/hooks" && ! -e "$d/commands" ]] || bad="$bad hooks-stripped"
  [[ ! -e "$d/alpha/link.md" ]] || bad="$bad symlink"
  [[ -z "$(find "$d" -perm -u+x -type f 2>/dev/null)" ]] || bad="$bad exec-bit"
  echo "$bad"
}
x27bad="$(x27check "$here/lib/extinstall.py")"
if [[ -z "$x27bad" ]]; then ok=0; else ok=1; fi
note "27x extinstall keeps SKILL.md and references, drops hooks/commands/scripts/symlinks, no exec bit" $ok "failed:$x27bad"
sed 's/DROP_DIRS = {"hooks", /DROP_DIRS = {/' "$here/lib/extinstall.py" >"$X27/mut.py"
x27m="$(x27check "$X27/mut.py")"; if cmp -s "$X27/mut.py" "$here/lib/extinstall.py"; then ok=1; elif [[ "$x27m" == *hooks-stripped* ]]; then ok=0; else ok=1; fi
note "27y mutant (hooks dir no longer dropped) goes RED on 27x" $ok "mutant verdict:$x27m"
x27r="$X27/rows.jsonl"; rm -f "$x27r"
cell "$x27r" "$good" skill noop
cell "$x27r" "$good" ext-fake noop EVAL_SKILLS_ROOT="$X27/root"
x27a="$(rowval "$x27r" arm 1)"; x27s="$(rowval "$x27r" skill_tree_sha 1)"; x27k="$(rowval "$x27r" skill_tree_sha 0)"
if [[ "$x27a" == ext-fake && -n "$x27s" && "$x27s" != "<absent>" && "$x27s" != "$x27k" && ! -e "$X27/root/PWNED" && ! -e "$tmp/PWNED" ]]; then ok=0; else ok=1; fi
note "27z ext arm row: arm ext-fake, skill_tree_sha of the installed set differs from the skill arm's, nothing of the external root ran" $ok "arm=$x27a ext=$x27s skill=$x27k"
cell "$X27/bad.jsonl" "$good" "ext-Bad_Label" noop; if [[ ! -s "$X27/bad.jsonl" ]]; then ok=0; else ok=1; fi
note "27za an arm label outside ext-[a-z0-9-] is refused (no row)" $ok "rows=$(nrows "$X27/bad.jsonl")"
fi
