#!/usr/bin/env bash
# monorepo-run.sh <target> -- run <target> in every unit of repo.yaml that has it; one line per
# unit; the first failure stops the run (exit 1). "Has it" is monorepo_check.py's one answer: for a service/database it is
# make's exit status for `make -C <unit> -q <target>`, nothing it prints; it reads package.json scripts for an app/package.
# The inspection asks make about a unit in a fixed order, by EXIT STATUS only (nothing printed is read), and every
# question after the first carries -o <each makefile make read> (--assume-old: no makefile is remade by it, so a
# makefile being remade can never be the thing that answers). 1) The list pass, always first: make -C <unit> -q -f <unit
# makefile> -f <list makefile> <random name>; the module-owned list makefile, written into a private temp dir, records
# $(MAKEFILE_LIST) in a file by a parse-time $(shell printf ...) and declares .PHONY: <random control name> with no
# rule; the exit status of the pass is not used for the verdict (it only picks the words of the finding when no list was written), and a list that is empty, or names something that does not exist as a
# path from the unit directory (a name with a space or a newline splits into words that do not), leaves the unit
# unanswerable: error, fail closed (a name that does exist is accepted, for example ../common.mk, which is also what -o
# names). The list file is written atomically (a name made in the private directory, then moved over the final name), so a pass that is cut at any moment leaves a complete list or none: the pass waits for make to exit; a pass that reaches its 5 s limit is killed like any other question (SIGKILL to its process group) and, when it had written its complete list, is not an error: that list is used. A pass that wrote no list is told apart in the finding: it timed out (the finding says it timed out listing the unit's makefiles, with the seconds), make could not read the Makefile (it exited non-zero, as with an error guard or a syntax error: the finding says so and gives the exit status), or the list names something that is not a path from the unit directory (the words above). A makefile that rewrites an included makefile on every parse (version.mk: FORCE with a recipe that writes it) makes make 4.3 restart during the list pass: the pass then runs to its 5 s limit and the complete list it already wrote is used, so the unit is judged correctly but costs about 5 s per inspection there (3.81: about 0.1 s). A generated makefile whose generation takes longer than the list pass's limit is cut at the limit and the unit is then an error or judged without it: measured on 3.81 and 4.3 with a generation of sleep 8 written through a redirect, the first inspection judges the unit without it (no rule for the target) after 5.1 s, the killed generation leaves the file EMPTY (0 bytes: the redirect created it and the kill skips make's delete-on-interrupt), the next inspections say the same in 0.1 s, and the user's own make verify fails (no rule to make target) until that file is deleted or regenerated; a generation that ends inside the limit leaves a complete file (2 s: present, one generation, under the list pass only). The list pass is the one place where an included makefile that has a rule may be remade (a parse-time $(shell
# ...) runs there too). 2) The control question: make -C <unit> -q -f <unit makefile> -f <list makefile> -o <each listed
# makefile> <control name>; it answers 0 only when every makefile make read has settled; non-zero or a timeout (a
# makefile that make still wants to remake and cannot pin: an included makefile that is missing and whose rule does not
# create it, or a makefile rule that never converges) is state error, fail closed: the unit's makefiles do not settle.
# 3) make -C <unit> -q -o ... <target>; only if that answers 0 does it ask make -C <unit> -q -B -o ... <target> (the
# same question with every file considered out of date, so the verdict does not depend on whether the unit's outputs are
# fresh); only if the last question asked answered 2 does it ask make -C <unit> -n -o ... <target>. The random-name
# probe for a catch-all (a %: rule or .DEFAULT:) is asked as question 3 too, with -o. Verdict: -q 1 = present; -q 0 and
# -q -B 1 = present (the target was only up to date), unless a file or directory named like the target sits beside the
# Makefile and the rule is not .PHONY (the real run says up to date: idle, with a .PHONY hint); -q -B 0 = idle (nothing
# to run even with everything out of date); an answer of 2 asks -n: 0 = present, 2 = missing. A question that times out is state error (the finding says: timed out, with the limit that applied to that question), the list pass included, except a list pass that timed out after writing its complete list, which is used, and once one question for a unit timed out nothing more is asked for that
# unit in this run: a unit costs at most 5 s for the list pass plus one timeout (5 s for the control, 5 s more for the control with no -o that follows a timed-out one, 20 s for another question). Under -q make executes the recipe lines marked + or containing $(MAKE) of the target and of its
# prerequisites, each recipe at most up to its first line that is neither (an upper bound: it stops at the first
# out-of-date prerequisite whose recipe starts with a plain line; a file target that a + line just created may be
# deleted again). The -B question executes the same classes of lines, passed on to sub-makes in question mode as well,
# but MORE of them, since nothing counts as up to date. Under -n make walks the WHOLE recipe, so every + / $(MAKE) line
# of the target and of all its out-of-date prerequisites runs (a sub-make in dry-run mode runs its + lines and not its
# plain lines). Apart from the remake in the list pass and from -n, no plain recipe line runs under any question. The
# judgment is the same on GNU make 3.81 and 4.3 for every shape measured, and the same before and after a real run (an
# included makefile that has a rule, with no rule that runs anything for the target, is idle, and so is verify: gen.mk
# with gen.mk such an included makefile; the same unit with verify: build or a $(MAKE) build line is present; an
# included makefile that a rule creates, or a generated makefile that carries the target, is judged like a plain one),
# except: a recipe made only of + / $(MAKE) lines that run nothing (verify: with +true, +@echo ok, or $(MAKE) check-fast
# with check-fast: ;): 3.81 answers 1 to -q (present), 4.3 answers 0 to -q and to -q -B (idle, fail-closed: such a
# recipe verifies nothing); verify: +false differs too (3.81: -q 2 and -n 2 = missing; 4.3: -q 1 = present) and on both
# the root make verify ends non-zero; an included makefile that is missing and whose rule does not create it (-include
# gen.mk with gen.mk: ; @true) is error on 3.81 for every target (the control does not settle) and, on 4.3, judged by
# the target alone (idle without a recipe, present with one). On GNU make 4.4.1 one more shape differs: `-o NAME` restarts for ever when NAME is made by a DOUBLE-COLON rule that has prerequisites (`Makefile:: Makefile.in`, `gen.mk:: gen.in`), where 3.81 and 4.3 end; the control with `-o` then times out (5 s), a second control with no `-o` decides (exit status 0: the unit is judged with no pins, as plain make answers it; a loop again: a timeout, error), so the judgment of those shapes is the same as on 4.3 and costs one more 5 s control. Measured: GNU make 3.81, 4.3 and 4.4.1; no other version was.
# An app/package runs the package.json scripts behind a target (monorepo_check.py TS_STEPS): check-fast = typecheck, test = test, verify = typecheck then test.
# A unit without an OPTIONAL target is `skip`; a unit without a MANDATORY one for its kind (monorepo_check.py MANDATORY) is
# a FAIL before any unit TARGET is run. The unit list is read fully before anything runs, each unit gets stdin from /dev/null,
# and the run asserts it ran as many units as it announced.
# The target `e2e` (make e2e) is the browser tier and is NOT a make target: the unit is asked in monorepo_check.py (an app with an
# `e2e` script has it; a service or database never does and is not asked), its scripts are `e2e:prepare` when declared and then
# `e2e`, and no unit having it prints a notice and exits 0. The root starts no container and sets no browser variable.
# A unit with e2e/shards (monorepo_check.read_shards, the 7th column of the `units e2e` listing) runs its prepare ONCE and then its `e2e`
# once per shard, in file order, as `pnpm --dir <unit> run e2e --project=<shard>`, EVERY shard even after one failed (CI's
# fail-fast: false), and the unit fails when any did: a unit that has outgrown one run may refuse to start unsharded.
# PYTHON / PNPM override the interpreters (tests use fakes).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
target="${1:?usage: monorepo-run.sh <target>}"
py="${PYTHON:-python3}"
pnpm_bin="${PNPM:-pnpm}"
# A child runs in the background and is waited for, so a TERM / HUP / INT to this script reaches a trap at once (a
# foreground child or a $(...) would defer the trap until it ends); the trap forwards TERM to the child, waits for its
# own cleanup and exits 128+n. monorepo_check.py does the same for its questions' process groups.
child=""
lst="$(mktemp "${TMPDIR:-/tmp}/monorepo-run.XXXXXX")" || { echo "monorepo-run: cannot make a temp file" >&2; exit 2; }
cleanup() { rm -f "$lst"; }
on_signal() {
  trap '' TERM HUP INT
  if [[ -n "$child" ]]; then kill -TERM "$child" 2>/dev/null; wait "$child" 2>/dev/null; fi
  cleanup
  exit $((128 + $1))
}
trap 'on_signal 15' TERM
trap 'on_signal 1' HUP
trap 'on_signal 2' INT
trap cleanup EXIT
run_child() { "$@" & child=$!; wait "$child"; local rc=$?; child=""; return $rc; }
# Dependency confusion (monorepo_check.py scope): scoped internal names, a pinned scope, nothing run before it fails closed.
run_child "$py" -B "$here/monorepo_check.py" scope "$root" || { echo "monorepo-run: the scope check failed (see above); no unit ran" >&2; exit 1; }
run_child "$py" -B "$here/monorepo_check.py" units "$root" "$target" > "$lst" || { echo "monorepo-run: cannot read repo.yaml or refused a unit path (see above)" >&2; exit 2; }
listing="$(cat "$lst")"
rows=()
while IFS= read -r row; do [[ -n "$row" ]] && rows+=("$row"); done <<<"$listing"
total=${#rows[@]}
will=0; missing=0
for row in ${rows[@]+"${rows[@]}"}; do
  IFS=$'\t' read -r id _kind path has must _steps _shards <<<"$row"
  if [[ "$has" == "1" ]]; then will=$((will + 1))
  elif [[ "$must" == "1" ]]; then echo "$target $id: FAIL (mandatory target $target missing in $path)"; missing=$((missing + 1)); fi
done
[[ $missing -eq 0 ]] || { echo "monorepo-run: $target refused, $missing unit(s) lack a mandatory target; no unit target was run" >&2; exit 1; }
echo "monorepo-run: $target will run in $will of $total unit(s)"
if [[ "$target" == e2e && $will -eq 0 ]]; then
  echo "monorepo-run: notice: no unit has a browser tier (an app whose package.json has an e2e script); nothing to run"
fi
ran=0
for row in ${rows[@]+"${rows[@]}"}; do
  IFS=$'\t' read -r id kind path has _must steps shards <<<"$row"
  if [[ "$has" != "1" ]]; then echo "$target $id: skip (no $target)"; continue; fi
  if [[ "$kind" == "service" || "$kind" == "database" || "$kind" == "cache" || "$kind" == "broker" || "$kind" == "infra" ]]; then
    run_child make -C "$root/$path" "$target" </dev/null
    rc=$?
  else
    # an app/package: the scripts behind the target, in order, from monorepo_check.py's ts_steps (the one table); the
    # first failing script stops the unit
    rc=0; failed=""; bad_shards=""
    IFS=, read -r -a scripts <<<"$steps"
    for sc in "${scripts[@]}"; do
      if [[ "$target" == e2e && "$sc" == e2e && -n "${shards:-}" && "$shards" != "-" ]]; then
        # the sharded tier: every shard runs (and is reported), the unit fails when any failed
        IFS=, read -r -a shard_list <<<"$shards"
        for sh in "${shard_list[@]}"; do
          run_child "$pnpm_bin" --dir "$root/$path" run "$sc" "--project=$sh" </dev/null
          src=$?
          if [[ $src -ne 0 ]]; then echo "$target $id: shard $sh FAIL ($src)"; rc=$src; bad_shards+="${bad_shards:+,}$sh"; else echo "$target $id: shard $sh ok"; fi
        done
        [[ -z "$bad_shards" ]] || failed=" in script $sc, failed shard(s): $bad_shards (every shard still ran)"
      else
        run_child "$pnpm_bin" --dir "$root/$path" run "$sc" </dev/null
        rc=$?
      fi
      if [[ $rc -ne 0 ]]; then [[ -n "$failed" ]] || failed=" in script $sc"; break; fi
    done
  fi
  if [[ $rc -ne 0 ]]; then echo "$target $id: FAIL ($rc)${failed:-}"; exit 1; fi
  ran=$((ran + 1))
  echo "$target $id: ok"
done
[[ $ran -eq $will ]] || { echo "monorepo-run: ran $ran unit(s), announced $will" >&2; exit 1; }
echo "monorepo-run: $target over $total unit(s)"
