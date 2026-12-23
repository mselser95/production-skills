#!/usr/bin/env bash
# skills-static-selftest.sh — prove skills-static.sh actually goes RED.
#
# The probe it tests was written because the DOCUMENTED structural gate
# (`skill-optimizer doctor --static`) is a third-party install that is absent on
# this machine, so it never ran and never failed, and because the built-in
# nearest thing (`claude plugin validate <skills-dir>`) passes a nested skill
# whose SKILL.md has been DELETED. A replacement written to fix "the gate never
# goes red" that is itself never proven to go red would be the same bug wearing
# a new name -- so every rule below has a fixture where its property is FALSE.
#
# Each case builds a throwaway skills root holding one deliberately broken
# prod-ops, runs the probe, and asserts on the exit code AND on the message, so
# a rule cannot pass a case by failing for some unrelated reason.
set -uo pipefail

probe="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/skills-static.sh"
[[ -r "$probe" ]] || { echo "selftest: cannot read $probe" >&2; exit 2; }

tmp=$(mktemp -d) || exit 2
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

pass=0 fail=0
# want_rc: expected exit code. want_msg: substring the output must contain.
run_case() {
  local desc="$1" want_rc="$2" want_msg="$3" root="$4" env_require_all="${5:-0}"
  local out rc
  out=$(SKILLS_STATIC_REQUIRE_ALL="$env_require_all" "$probe" "$root" 2>&1); rc=$?
  if [[ "$rc" == "$want_rc" ]] && [[ "$out" == *"$want_msg"* ]]; then
    printf '  ok   %s\n' "$desc"; pass=$((pass + 1))
  else
    printf '  BAD  %s\n       wanted rc=%s and message containing %q\n       got rc=%s: %s\n' \
      "$desc" "$want_rc" "$want_msg" "$rc" "$(printf '%s' "$out" | tr '\n' '|')"
    fail=$((fail + 1))
  fi
}

# A structurally VALID prod-ops, used as the healthy baseline and as the base
# every mutation is applied to.
mk_root() { # mk_root <name> ; echoes the root path
  local r="$tmp/$1/skills"; mkdir -p "$r/prod-ops"
  cat >"$r/prod-ops/SKILL.md" <<'EOF'
---
name: prod-ops
description: A valid description, non-empty, so the baseline is green.
---
body
EOF
  printf '%s' "$r"
}

echo "skills-static selftest"

# --- 0. the baseline must be GREEN --------------------------------------------
# Without this, every case below could be "passing" because the probe fails on
# everything, which proves nothing about the rules.
r=$(mk_root base)
run_case "a structurally valid skill passes" 0 "structurally valid" "$r"

# --- 1. SKILL.md missing entirely ---------------------------------------------
# The case `claude plugin validate` passes silently. This is the whole reason
# the probe exists, so it is the first mutation.
r=$(mk_root nomd); rm "$r/prod-ops/SKILL.md"
run_case "a skill directory with no SKILL.md fails" 1 "no readable SKILL.md" "$r"

# --- 2. no frontmatter delimiter on line 1 ------------------------------------
r=$(mk_root nofm); printf 'just prose, no frontmatter\n' >"$r/prod-ops/SKILL.md"
run_case "SKILL.md not opening with --- fails" 1 "does not open with a --- frontmatter delimiter" "$r"

# --- 3. frontmatter opened and never closed -----------------------------------
r=$(mk_root unclosed); printf -- '---\nname: prod-ops\ndescription: x\n' >"$r/prod-ops/SKILL.md"
run_case "an unclosed frontmatter block fails" 1 "never closed" "$r"

# --- 4. frontmatter that is not valid YAML ------------------------------------
# The case a grep-based check waves through: `grep name:` matches happily while
# the block will not load. `[unclosed` is a YAML flow sequence with no bracket.
r=$(mk_root badyaml); printf -- '---\nname: [unclosed\ndescription: x\n---\nbody\n' >"$r/prod-ops/SKILL.md"
run_case "frontmatter that does not parse as YAML fails" 1 "does not parse as YAML" "$r"

# --- 5. description present but empty -----------------------------------------
# Structurally intact, loads fine, and the skill is unreachable in practice
# because the description is the only text the model sees when choosing a skill.
r=$(mk_root emptydesc); printf -- '---\nname: prod-ops\ndescription:\n---\nbody\n' >"$r/prod-ops/SKILL.md"
run_case "an empty description fails" 1 "no non-empty description" "$r"

# --- 6. name missing ----------------------------------------------------------
r=$(mk_root noname); printf -- '---\ndescription: x\n---\nbody\n' >"$r/prod-ops/SKILL.md"
run_case "a missing name fails" 1 "no non-empty name" "$r"

# --- 7. name disagreeing with the directory -----------------------------------
r=$(mk_root badname); printf -- '---\nname: prod-something-else\ndescription: x\n---\nbody\n' >"$r/prod-ops/SKILL.md"
run_case "a name that contradicts its directory fails" 1 "does not match its directory" "$r"

# --- 8. dangling reference symlink --------------------------------------------
# Fails at USE time rather than check time if nobody looks: the skill loads,
# and only a run that needs the reference discovers it resolves to nothing.
r=$(mk_root dangling); mkdir -p "$r/prod-ops/references"
ln -s "$tmp/definitely-not-here.md" "$r/prod-ops/references/ghost.md"
run_case "a dangling reference symlink fails" 1 "dangling symlink" "$r"

# --- 9. ZERO INPUTS -----------------------------------------------------------
# A sweep whose subject list came back empty must not report clean. Exit 2, so
# "found nothing to check" is distinguishable from "checked and all good" (0)
# and from "checked and something is broken" (1).
mkdir -p "$tmp/empty/skills"
run_case "a root with no skills at all is not a pass" 2 "a check with no subjects is not a pass" "$tmp/empty/skills"

# --- 10. length IS checked (description > 400 chars) --------------------------
# This SUPERSEDES the earlier case here, "a 4000-char description does NOT fail
# (no invented bound)", which documented the old decision: no length check,
# because the 1024 bound was unmeasured. The measurement now exists (107 skills,
# 50,659 chars, about 12.6k tokens per turn, 2026-10-02), so the decision is
# reversed and that case is turned into its opposite.
r=$(mk_root longdesc)
{ printf -- '---\nname: prod-ops\ndescription: '; head -c 4000 </dev/zero | tr '\0' 'x'; printf -- '\n---\nbody\n'; } >"$r/prod-ops/SKILL.md"
run_case "a 4000-char description fails (bound is measured)" 1 "over the 400-char bound" "$r"
r=$(mk_root desc401)
{ printf -- '---\nname: prod-ops\ndescription: '; head -c 401 </dev/zero | tr '\0' 'x'; printf -- '\n---\nbody\n'; } >"$r/prod-ops/SKILL.md"
run_case "a 401-char description fails and names ## When to use" 1 "## When to use" "$r"
# Boundary: exactly DESC_MAX chars is allowed; pins `>` against `>=` / DESC_MAX=399.
r=$(mk_root desc400)
{ printf -- '---\nname: prod-ops\ndescription: '; head -c 400 </dev/zero | tr '\0' 'x'; printf -- '\n---\nbody\n'; } >"$r/prod-ops/SKILL.md"
run_case "an exactly-400-char description passes (boundary)" 0 "structurally valid" "$r"

# --- 11/12. a skill missing ENTIRELY -------------------------------------------
# The first version of the probe skipped a missing directory unconditionally, so
# deleting prod-ops outright produced "ok -- 8 skill(s) structurally valid" and
# exit 0 -- checked-and-none confused with nothing-checked, in a file written to
# enforce that very distinction. The two cases below pin BOTH readings, because
# fixing it in only one direction would break every fixture here (each holds a
# single skill, so ten of the eleven are legitimately absent).
r=$(mk_root subset)   # 1 of 11 present, lenient: an explicit root is a subset
run_case "an explicit root holding a subset is fine (lenient)" 0 "structurally valid" "$r" 0
r=$(mk_root strict)   # same tree, strict: the other ten are a hole
run_case "the same subset under REQUIRE_ALL fails for the missing ten" 1 "the eleven are a fixed list" "$r" 1

# --- 13/14. orchestrator skills must reference dispatch-message.md --------------
# The fixtures above use prod-ops (not an orchestrator). These use prod-spec.
mk_spec() { # mk_spec <name> <with-mention 0|1> <with-link 0|1>
  local r="$tmp/$1/skills"; mkdir -p "$r/prod-spec/references"
  { printf -- '---\nname: prod-spec\ndescription: valid.\n---\nbody\n'
    [[ "$2" == 1 ]] && printf 'Dispatch messages follow `references/dispatch-message.md`.\n'; } >"$r/prod-spec/SKILL.md"
  if [[ "$3" == 1 ]]; then printf -- '# Dispatch message — fixed section order, static to dynamic\n\nValid format\n' >"$tmp/$1/dispatch-message.md"; ln -s "$tmp/$1/dispatch-message.md" "$r/prod-spec/references/dispatch-message.md"
  else ln -s "$tmp/$1/missing.md" "$r/prod-spec/references/dispatch-message.md"; fi
  printf '%s' "$r"
}
r=$(mk_spec orch_ok 1 1)
run_case "an orchestrator with mention and symlink passes" 0 "structurally valid" "$r"
r=$(mk_spec orch_nomention 0 1)
run_case "an orchestrator without the dispatch-message.md mention fails" 1 "does not reference dispatch-message.md" "$r"
# The generic dangling-symlink rule fires too; this asserts the dispatch-message
# rule's own message so the case proves the new rule, not only the old one.
r=$(mk_spec orch_dangling 1 0)
run_case "an orchestrator with a dangling dispatch-message symlink fails" 1 "references/dispatch-message.md does not resolve to the dispatch-message format" "$r"

# --- 16. orchestrator symlink pointing at a different file -----------------------
# The new check in case 4 verifies both the basename and the H1. This case proves
# that a symlink to an existing file with the WRONG name or content fails.
mk_spec_wrong() { # mk_spec_wrong <name> - points dispatch-message.md to change-plan.md
  local r="$tmp/$1/skills"; mkdir -p "$r/prod-spec/references"
  printf -- '---\nname: prod-spec\ndescription: valid.\n---\nbody\nDispatch messages follow `references/dispatch-message.md`.\n' >"$r/prod-spec/SKILL.md"
  printf -- '# Format: change-plan\n\nWrong format\n' >"$r/prod-spec/references/change-plan.md"
  ln -s "$r/prod-spec/references/change-plan.md" "$r/prod-spec/references/dispatch-message.md"
  printf '%s' "$r"
}
r=$(mk_spec_wrong orch_wrongfile)
run_case "an orchestrator with dispatch-message.md pointing to a different file fails" 1 "references/dispatch-message.md does not resolve to the dispatch-message format" "$r"

# --- 17/18. the basename check and the H1 check are each pinned ALONE ------------
# Case 16 has both the wrong basename and the wrong H1, so removing either check
# keeps it red. These two vary one property each.
mk_spec_one() { # mk_spec_one <name> <target-basename> <h1 text>
  local r="$tmp/$1/skills"; mkdir -p "$r/prod-spec/references"
  printf -- '---\nname: prod-spec\ndescription: valid.\n---\nbody\nDispatch messages follow `references/dispatch-message.md`.\n' >"$r/prod-spec/SKILL.md"
  printf -- '%s\n\nbody\n' "$3" >"$tmp/$1/$2"
  ln -s "$tmp/$1/$2" "$r/prod-spec/references/dispatch-message.md"
  printf '%s' "$r"
}
r=$(mk_spec_one orch_noh1 dispatch-message.md '# Something else entirely')
run_case "a file named dispatch-message.md WITHOUT the H1 fails (pins the H1 check)" 1 "references/dispatch-message.md does not resolve to the dispatch-message format" "$r"
r=$(mk_spec_one orch_othername other-name.md '# Dispatch message — fixed section order, static to dynamic')
run_case "a file WITH the H1 but another name fails (pins the basename check)" 1 "references/dispatch-message.md does not resolve to the dispatch-message format" "$r"

# --- 19. PyYAML missing: the gate fails AND names the cause ---------------------
# Without the ImportError guard the traceback had no "ERR " prefix, so the probe
# reported an EMPTY name and description for every skill: a wrong cause. A shim
# yaml.py that raises ImportError on PYTHONPATH simulates the missing package.
shim="$tmp/noyaml"; mkdir -p "$shim"
printf 'raise ImportError("simulated: no module named yaml")\n' >"$shim/yaml.py"
r=$(mk_root noyaml)
out=$(PYTHONPATH="$shim" SKILLS_STATIC_REQUIRE_ALL=0 "$probe" "$r" 2>&1); rc=$?
if [[ "$rc" == 1 ]] && [[ "$out" == *"PyYAML is not installed"* ]]; then
  printf '  ok   %s\n' "without PyYAML the gate fails and names the missing package"; pass=$((pass + 1))
else
  printf '  BAD  without PyYAML the gate must fail naming PyYAML\n       got rc=%s: %s\n' "$rc" "$(printf '%s' "$out" | tr '\n' '|')"
  fail=$((fail + 1))
fi

# --- 20. a file the preamble orders loaded must exist and resolve to _shared ----
# A deleted link is not dangling, so no other rule sees it. The list comes from
# the preamble text; the control is green, then the link is removed, then pointed
# at a same-named file outside _shared.
mk_pre() { # mk_pre <name>
  local r="$tmp/$1/skills"; mkdir -p "$r/prod-ops/references" "$tmp/$1/_shared"
  printf -- '---\nname: prod-ops\ndescription: valid.\n---\nbody\n' >"$r/prod-ops/SKILL.md"
  printf 'rules\nloads `extra-guide.md` (shipped beside this file) first.\n' >"$tmp/$1/_shared/preamble.md"
  printf '# guide\n' >"$tmp/$1/_shared/extra-guide.md"
  ln -s ../../../_shared/preamble.md "$r/prod-ops/references/preamble.md"
  ln -s ../../../_shared/extra-guide.md "$r/prod-ops/references/extra-guide.md"
  printf '%s' "$r"
}
r=$(mk_pre pre_ok)
run_case "control: preamble-named reference linked to _shared passes" 0 "structurally valid" "$r"
r=$(mk_pre pre_gone); rm "$r/prod-ops/references/extra-guide.md"
run_case "a preamble-named reference whose link was deleted fails" 1 "references/extra-guide.md is missing" "$r"
r=$(mk_pre pre_wrong); rm "$r/prod-ops/references/extra-guide.md"; mkdir "$tmp/pre_wrong/other"; printf '# x\n' >"$tmp/pre_wrong/other/extra-guide.md"
ln -s ../../../other/extra-guide.md "$r/prod-ops/references/extra-guide.md"
run_case "a preamble-named reference resolving outside _shared fails" 1 "does not resolve to the _shared file" "$r"

# A name that wraps onto the next line is found (form: "shipped beside this file as
# `x.md` where a skill ..."), and that form is conditional: absent is fine, present
# and wrong is not. Here the wrapped, required name is deleted -> must fail.
r=$(mk_pre pre_wrap); rm "$r/prod-ops/references/extra-guide.md"
printf 'rules (a format, shipped beside this file as\n`extra-guide.md`) done\n' >"$tmp/pre_wrap/_shared/preamble.md"
run_case "a wrapped required name is found: deleted link fails" 1 "references/extra-guide.md is missing" "$r"
# Reworded phrase: the rule matches nothing and must FAIL, not pass silently.
r=$(mk_pre pre_reword)
printf 'rules\nloads `extra-guide.md` (it ships next to this file) first.\n' >"$tmp/pre_reword/_shared/preamble.md"
run_case "a reworded phrase that matches no file fails as matched-nothing" 1 "matched nothing" "$r"
# Only the REQUIRED form reworded while a conditional form still matches: the
# required file would go unchecked with rc 0 if the guard counted both together.
r=$(mk_pre pre_reqword); rm "$r/prod-ops/references/extra-guide.md"
printf 'rules (a format, shipped beside this file as\n`cond-guide.md` where a skill uses it)\nloads `extra-guide.md` (it ships next to this file) first.\n' >"$tmp/pre_reqword/_shared/preamble.md"
run_case "required form reworded, conditional intact: fails as required-form matched nothing" 1 "in its required form" "$r"

# A regular file in place of the link: in a source checkout (_shared beside the
# skills root) it must equal the source; identical is fine, stale fails.
mk_copy() { # mk_copy <name> <content>: link replaced by a regular file
  local r; r=$(mk_pre "$1"); cp -R "$tmp/$1/_shared" "$r/_shared"
  rm "$r/prod-ops/references/extra-guide.md"
  printf '%s\n' "$2" >"$r/prod-ops/references/extra-guide.md"
  printf '%s' "$r"
}
r=$(mk_copy copy_same '# guide')
run_case "control: an identical regular-file copy passes" 0 "structurally valid" "$r"
r=$(mk_copy copy_stale '# stale')
run_case "a stale regular-file copy fails" 1 "is a stale copy of _shared/extra-guide.md" "$r"
# Installed tree: no _shared beside the root, a regular file is today's behaviour.
r=$(mk_copy copy_inst '# stale'); rm -rf "$r/_shared"
run_case "an installed tree (no _shared) keeps a regular file" 0 "structurally valid" "$r"

# --- SQL blocks in opted-in references (sql-parse marker) ---------------------
# The rule reads a references file only when it carries the marker line; every property below
# has a fixture where it is false, and the unmarked file proves the rule is opt-in.
mk_sql() { # mk_sql <name> <file body>: prod-ops with one references/q.md
  local r; r=$(mk_root "$1"); mkdir -p "$r/prod-ops/references"
  printf '%s\n' "$2" >"$r/prod-ops/references/q.md"
  printf '%s' "$r"
}
FENCE='```'
r=$(mk_sql sql_ok "<!-- sql-parse -->
${FENCE}sql
SELECT a FROM t WHERE b = ANY(\$1::int[]);
UPDATE t SET a = 1 WHERE (b = 2);
${FENCE}")
run_case "a marked file whose sql fence parses passes" 0 "structurally valid" "$r"
r=$(mk_sql sql_paren "<!-- sql-parse -->
${FENCE}sql
SELECT count(* FROM t;
${FENCE}")
run_case "a marked sql fence with an unclosed parenthesis fails" 1 "sql block 1" "$r"
r=$(mk_sql sql_semi "<!-- sql-parse -->
${FENCE}sql
SELECT 1;
SELECT 2
${FENCE}")
run_case "a marked sql fence whose last statement has no ; fails" 1 "no terminating" "$r"
r=$(mk_sql sql_none "<!-- sql-parse -->
only prose here")
run_case "the marker with no sql fence fails (checks nothing)" 1 "checks nothing" "$r"
r=$(mk_sql sql_unmarked "${FENCE}sql
SELECT count(* FROM t
${FENCE}")
run_case "an unmarked file holding a sql fence fails (marker or opt-out required)" 1 "neither" "$r"
r=$(mk_sql sql_off "<!-- sql-parse: off -- other dialect, not Postgres syntax -->
${FENCE}sql
SELECT count(* FROM t
${FENCE}")
run_case "an opt-out with a reason is accepted and its fence is not parsed" 0 "structurally valid" "$r"
r=$(mk_sql sql_off_noreason "<!-- sql-parse: off -->
${FENCE}sql
SELECT 1;
${FENCE}")
run_case "an opt-out without a reason fails" 1 "without a reason" "$r"
r=$(mk_sql sql_nofence "plain prose, no sql fence at all")
run_case "a file with no sql fence and no marker is fine" 0 "structurally valid" "$r"

# --- MUTATION CASES: one planted change per COPY of the probe; the copy and BOTH fixture roots live INSIDE one dir ($tmp/m-<name>) ---
# The anchor must hit exactly once, the mutant must parse (bash -n) and differ from the original, else BAD. The real probe and the
# mutant must each give EXACTLY "rc=N fails=K marker=H" (K = FAIL lines, H = lines carrying <marker>) on the same broken fixture.
mutant() { # name old new fixture-fn marker real-want mut-want
  local md="$tmp/m-$1" rr mr red=0 out
  mkdir -p "$md"
  if ! OLD="$2" NEW="$3" SRC="$probe" OUT="$md/skills-static.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$probe" "$md/skills-static.sh" ||
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  ! bash -n "$md/skills-static.sh"; then
    printf '  BAD  [mutation %s]\n       anchor not hit exactly once, mutant identical to the original, or it does not parse\n' "$1"; fail=$((fail + 1)); return 0
  fi
  chmod +x "$md/skills-static.sh"
  rr=$(mk_root "m-$1/real"); mr=$(mk_root "m-$1/mut"); "$4" "$rr"; "$4" "$mr"
  out=$("$probe" "$rr" 2>&1); rr="rc=$? fails=$(grep -c '^  FAIL' <<<"$out") marker=$(grep -cF "$5" <<<"$out")"
  out=$("$md/skills-static.sh" "$mr" 2>&1); mr="rc=$? fails=$(grep -c '^  FAIL' <<<"$out") marker=$(grep -cF "$5" <<<"$out")"
  [[ "$rr" == "$6" && "$mr" == "$7" ]] && red=1
  if (( red )); then printf '  ok   [mutation %s] real %s, mutant %s\n' "$1" "$rr" "$mr"; pass=$((pass + 1)); echo "MUTATION-RED: $1"
  else printf '  BAD  [mutation %s not RED]\n       real=%s want %s; mutant=%s want %s\n' "$1" "$rr" "$6" "$mr" "$7"; fail=$((fail + 1)); fi
}
fx_emptydesc() { printf -- '---\nname: prod-ops\ndescription:\n---\nbody\n' >"$1/prod-ops/SKILL.md"; }
fx_badname() { printf -- '---\nname: prod-something-else\ndescription: x\n---\nbody\n' >"$1/prod-ops/SKILL.md"; }
fx_nomd() { rm "$1/prod-ops/SKILL.md"; }
# 1. the non-empty-description rule neutralised -> an empty description is called structurally valid
mutant desc-rule-off '[[ -n "$desc" ]] || fail' ': || fail' fx_emptydesc "no non-empty description" "rc=1 fails=1 marker=1" "rc=0 fails=0 marker=0"
# 2. the name-vs-directory rule compares the name with itself -> a skill registered under the wrong name passes
mutant name-dir-rule-off '[[ -n "$name" && "$name" != "$s" ]]' '[[ -n "$name" && "$name" != "$name" ]]' fx_badname "does not match its directory" "rc=1 fails=1 marker=1" "rc=0 fails=0 marker=0"
# 3. the missing-entrypoint rule never fires -> the probe falls through to a DIFFERENT failure for a deleted SKILL.md
mutant missing-skillmd-rule-off 'if [[ ! -r "$md" ]]; then' 'if [[ ! -r "$md" && -n "" ]]; then' fx_nomd "no readable SKILL.md" "rc=1 fails=1 marker=1" "rc=1 fails=1 marker=0"

echo
if (( fail > 0 )); then
  echo "skills-static selftest: ${fail} case(s) BAD, ${pass} ok" >&2
  exit 1
fi
echo "skills-static selftest: ok -- ${pass} case(s), every rule demonstrated firing on a fixture where its property is false"
