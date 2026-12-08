# Root Makefile: discovers the units in repo.yaml and runs the same-named target in each
# one. No unit's logic lives here; a unit keeps its own Makefile (or package.json script).
# settings-check runs FIRST for check-fast and verify: a red check stops before any unit TARGET is run.
# Unit has target T is make's own verdict by exit status, see README, limits. The inspection asks make about a unit in a fixed order, by EXIT STATUS only (nothing printed is read), and every question after the first carries -o <each makefile make read> (--assume-old: no makefile is remade by it, so a makefile being remade can never be the thing that answers). 1) The list pass, always first: make -C <unit> -q -f <unit makefile> -f <list makefile> <random name>; the module-owned list makefile, written into a private temp dir, records $(MAKEFILE_LIST) in a file by a parse-time $(shell printf ...) and declares .PHONY: <random control name> with no rule; the exit status of the pass is not used for the verdict (it only picks the words of the finding when no list was written), and a list that is empty, or names something that does not exist as a path from the unit directory (a name with a space or a newline splits into words that do not), leaves the unit unanswerable: error, fail closed (a name that does exist is accepted, for example ../common.mk, which is also what -o names). The list file is written atomically (a name made in the private directory, then moved over the final name), so a pass that is cut at any moment leaves a complete list or none: the pass waits for make to exit; a pass that reaches its 5 s limit is killed like any other question (SIGKILL to its process group) and, when it had written its complete list, is not an error: that list is used. A pass that wrote no list is told apart in the finding: it timed out (the finding says it timed out listing the unit's makefiles, with the seconds), make could not read the Makefile (it exited non-zero, as with an error guard or a syntax error: the finding says so and gives the exit status), or the list names something that is not a path from the unit directory (the words above). A makefile that rewrites an included makefile on every parse (version.mk: FORCE with a recipe that writes it) makes make 4.3 restart during the list pass: the pass then runs to its 5 s limit and the complete list it already wrote is used, so the unit is judged correctly but costs about 5 s per inspection there (3.81: about 0.1 s). A generated makefile whose generation takes longer than the list pass's limit is cut at the limit and the unit is then an error or judged without it: measured on 3.81 and 4.3 with a generation of sleep 8 written through a redirect, the first inspection judges the unit without it (no rule for the target) after 5.1 s, the killed generation leaves the file EMPTY (0 bytes: the redirect created it and the kill skips make's delete-on-interrupt), the next inspections say the same in 0.1 s, and the user's own make verify fails (no rule to make target) until that file is deleted or regenerated; a generation that ends inside the limit leaves a complete file (2 s: present, one generation, under the list pass only). The list pass is the one place where an included makefile that has a rule may be remade (a parse-time $(shell ...) runs there too). 2) The control question: make -C <unit> -q -f <unit makefile> -f <list makefile> -o <each listed makefile> <control name>; it answers 0 only when every makefile make read has settled; non-zero or a timeout (a makefile that make still wants to remake and cannot pin: an included makefile that is missing and whose rule does not create it, or a makefile rule that never converges) is state error, fail closed: the unit's makefiles do not settle. 3) make -C <unit> -q -o ... <target>; only if that answers 0 does it ask make -C <unit> -q -B -o ... <target> (the same question with every file considered out of date, so the verdict does not depend on whether the unit's outputs are fresh); only if the last question asked answered 2 does it ask make -C <unit> -n -o ... <target>. The random-name probe for a catch-all (a %: rule or .DEFAULT:) is asked as question 3 too, with -o. Verdict: -q 1 = present; -q 0 and -q -B 1 = present (the target was only up to date), unless a file or directory named like the target sits beside the Makefile and the rule is not .PHONY (the real run says up to date: idle, with a .PHONY hint); -q -B 0 = idle (nothing to run even with everything out of date); an answer of 2 asks -n: 0 = present, 2 = missing. A question that times out is state error (the finding says: timed out, with the limit that applied to that question), the list pass included, except a list pass that timed out after writing its complete list, which is used, and once one question for a unit timed out nothing more is asked for that unit in this run: a unit costs at most 5 s for the list pass plus one timeout (5 s for the control, 5 s more for the control with no -o that follows a timed-out one, 20 s for another question). Under -q make executes the recipe lines marked + or containing $(MAKE) of the target and of its prerequisites, each recipe at most up to its first line that is neither (an upper bound: it stops at the first out-of-date prerequisite whose recipe starts with a plain line; a file target that a + line just created may be deleted again). The -B question executes the same classes of lines, passed on to sub-makes in question mode as well, but MORE of them, since nothing counts as up to date. Under -n make walks the WHOLE recipe, so every + / $(MAKE) line of the target and of all its out-of-date prerequisites runs (a sub-make in dry-run mode runs its + lines and not its plain lines). Apart from the remake in the list pass and from -n, no plain recipe line runs under any question. The judgment is the same on GNU make 3.81 and 4.3 for every shape measured, and the same before and after a real run (an included makefile that has a rule, with no rule that runs anything for the target, is idle, and so is verify: gen.mk with gen.mk such an included makefile; the same unit with verify: build or a $(MAKE) build line is present; an included makefile that a rule creates, or a generated makefile that carries the target, is judged like a plain one), except: a recipe made only of + / $(MAKE) lines that run nothing (verify: with +true, +@echo ok, or $(MAKE) check-fast with check-fast: ;): 3.81 answers 1 to -q (present), 4.3 answers 0 to -q and to -q -B (idle, fail-closed: such a recipe verifies nothing); verify: +false differs too (3.81: -q 2 and -n 2 = missing; 4.3: -q 1 = present) and on both the root make verify ends non-zero; an included makefile that is missing and whose rule does not create it (-include gen.mk with gen.mk: ; @true) is error on 3.81 for every target (the control does not settle) and, on 4.3, judged by the target alone (idle without a recipe, present with one). On GNU make 4.4.1 one more shape differs: `-o NAME` restarts for ever when NAME is made by a DOUBLE-COLON rule that has prerequisites (`Makefile:: Makefile.in`, `gen.mk:: gen.in`), where 3.81 and 4.3 end; the control with `-o` then times out (5 s), a second control with no `-o` decides (exit status 0: the unit is judged with no pins, as plain make answers it; a loop again: a timeout, error), so the judgment of those shapes is the same as on 4.3 and costs one more 5 s control. Measured: GNU make 3.81, 4.3 and 4.4.1; no other version was.
SHELL := /bin/bash
.PHONY: check-fast verify test settings-check changeset-check lock lock-check lock-verify e2e

check-fast verify: settings-check
	@bash scripts/monorepo-run.sh $@

test:
	@bash scripts/monorepo-run.sh $@

# The browser tier of every unit that has one (README, "Browser tiers"): its e2e:prepare when declared, then its e2e. NOT part of
# check-fast, verify or test: it needs the unit's runner image and the root starts no container. No unit has a tier: a notice, exit 0.
e2e:
	@bash scripts/monorepo-run.sh e2e

settings-check:
	@bash scripts/monorepo-settings-check.sh

# Changesets without @changesets/cli: validates every .changeset/*.md and, with BASE=<ref>, fails when a package's src/ changed
# since that ref and no changeset names the package. No BASE: the changesets alone. Node standard library only.
# BASE reaches the script through the ENVIRONMENT (CHANGESET_BASE), never through the recipe's shell line, so a value
# like `x;echo y` is data, and `:= $(value BASE)` never expands it ($(shell ...) in BASE runs nothing); the script refuses anything that is not a plain git ref (exit 2, clear message).
# make EXPANDS a command-line variable when it exports it to a recipe, so BASE='$$(shell ...)' (or one naming another
# command-line variable) would run before the script starts: whenever this goal is among the goals no command-line variable is exported.
ifneq ($(filter changeset-check,$(MAKECMDGOALS)),)
$(foreach v,$(.VARIABLES),$(if $(filter command line,$(origin $(v))),$(eval unexport $(v))))
endif
ifneq ($(origin BASE),undefined)
export CHANGESET_BASE := $(value BASE)
endif
changeset-check:
	@node scripts/changeset-check.mjs

# The lockfile is GENERATED, never shipped (it names the repository's own package scope): `make lock`
# writes/updates the root pnpm-lock.yaml (needs the registry); `make lock-check` fails when the
# lockfile is missing or does not match the workspace manifests, and runs OFFLINE (no store, no
# registry needed). lock-check is not a prerequisite of `verify`: a fresh scaffold has no lockfile
# until `make lock`, and a repository with no TypeScript unit may have no pnpm on its CI image.
lock:
	@pnpm install --lockfile-only --ignore-scripts

lock-check:
	@pnpm install --frozen-lockfile --lockfile-only --ignore-scripts --offline

# lock-check proves the lockfile matches the manifests, offline. pnpm then TRUSTS every transitive edge in it
# and never re-checks release age, so lock-verify (NETWORK) proves each locked name@version, edge, integrity
# and publish time against the registry's own manifests; it fails closed and never re-resolves.
lock-verify:
	@python3 -I -B scripts/lock-verify.py --root . pnpm-lock.yaml pnpm-workspace.yaml
