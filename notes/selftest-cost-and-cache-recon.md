# Recon: where the checks' time goes, and what a content cache needs

Target: worktree `.wt/stcache` (branch `ops/selftest-cache`, = master 9c5c6d4). Method: static reading only, no check was run on this host.
Paths below are relative to that worktree unless they start with `notes/` or `STATE.md` (those are in `.wt/goal/`).
Wall times quoted are the owner's (CI image, ubuntu 26.04, 2 CPUs); nothing here was measured by me. Estimates are labelled ESTIMATE.

## 1. Call graph of the gates

### 1.1 Makefile targets (all the expensive ones are one-line callers of the recorder)
- `check-fast` = `bash scripts/evidence-record.sh --run check-fast` (Makefile:49-50). `gates` = `--run gates` (Makefile:114-115). `selftests` = `--run selftests` (Makefile:182-185). `evidence` = `--attest` (Makefile:205-209).
- `lint` = `bash scripts/lint-parallel.sh` (Makefile:107-110). `verify` = `check-fast selftests invariants tcb mutation` (Makefile:128). `mutation` = `bash scripts/mutation-baseline.sh` (Makefile:156-157). `tcb` = `install.sh --verify` (Makefile:187-188). `invariants` loops `verification/ratified/inv-*.sh`, and runs a FAILING one a second time only to print its tail (Makefile:140-153).

### 1.2 `scripts/evidence-record.sh`
- GATES array (scripts/evidence-record.sh:133-160), 20 entries, groups at :162-164: pre = `ci-workflows-valid` (make actionlint), `shell-correctness` (make lint); post = `mutation-trend`, `ratified-invariants`, `tcb-integrity`; agg = `probe-selftests`; the other 14 are `main` (`make gates`).
- `check-fast` plan = pre then main, in array order (:285, `ids_of_group pre; ids_of_group main`). `gates` = main only. `probe-selftests` is NOT in check-fast or gates (agg).
- Each gate: `bash scripts/run-once.sh "$id" -- "${ARGV[@]}"` (:260-266), serial, stop at first failure (:291-295).
- SUITES (:186-191 globs: `_shared/probes/*-selftest.sh`, `_shared/probes/tests/*-selftest.sh`, `scripts/tests/*-selftest.sh`, `prod-new/modules/*/scripts/tests/*-selftest.sh`, + 3 template-only suites :192-196). Resolved in :210-232, de-duplicated.
- `run_suites` (:268-277): a plain serial `for t in "${SUITES[@]}"` loop; each suite = `bash scripts/run-once.sh --quiet --count "selftest:$t" -- bash "$t"` (:273); stop at the first failing suite. Concurrency = 1. On failure it prints the tail run-once captured (:273); it does NOT re-run the suite (the old retry is gone: STATE.md:449 "retry ... gone with the runner").
- `--attest` (`make evidence`): takes a gate from `.evidence/results.tsv` if a same-run/same-argv/same-tree line exists, else executes it through run-once (evidence-record.sh header :50-62; execute path ~:413-417 `bash scripts/run-once.sh "$name" -- "${ARGV[@]}"`). `probe-selftests` is attested only if every suite has its own line (header :64-66).

### 1.3 `scripts/run-once.sh`
- Runs one argv under `env -i` + allowlist (ALLOW, :126-), appends a 14-column TSV line `v3|id|command|exit|duration_ms|output_sha256|utc|epoch|tree|run|count|evidence|env|runner` (header :52-56) to `${EVIDENCE_RESULTS:-.evidence/results.tsv}` (:114). No `EVIDENCE_RUN_ID` => runs, writes nothing, attests nothing (header :41-47, :116).

### 1.4 `scripts/mutation-baseline.sh`
- Check mode reads suite counts from `run-once.sh counts` (:67-74), executes a suite itself ONLY when no trusted line exists (:86-91 `out=$(bash "$t" 2>&1)`). `--write` always executes every suite (header :64-66 "--write is a maintainer action and always executes"): that is the 5-13 minute run. Its own suite glob is only `_shared/probes`, `_shared/probes/tests`, `scripts/tests` (:75), so module and template suites have no row in `benchmarks/mutation-baseline.md` (confirmed: db-observability, db-pin-check, changed-line-coverage etc. are absent from that file).

### 1.5 `scripts/lint-parallel.sh` (`make lint`)
- One shellcheck per real file, parallel, `LINT_JOBS` default `min(4, cores)` and capped by cgroup `cpu.max` (scripts/lint-parallel.sh:89-104; Makefile:107). No cache (Makefile:56-60 "NO CACHE"). Largest file `verify-standard.sh` ~3 s CPU is the floor (Makefile:85-86).

### 1.6 `_shared/probes/shard-selftest.sh` / `_shared/probes/verify-standard.sh`
- `shard-selftest.sh` is a normal suite picked up by the `_shared/probes/*-selftest.sh` glob; it runs the REAL `go` (`REAL_GO`, `_shared/probes/shard-selftest.sh:40-41`) and `verify-standard.sh` (6333 lines) against a throwaway Go fixture repo (:44-67).
- `verify-standard.sh` is not a gate of this repo: evidence-record.sh:9-10 and :439 say it is Go-only and refuses to run here; it only runs in the `scaffold` job's generated repo (`make check-fast`, pr.yaml:429-438) and as the subject of shard-selftest / probe-false-fail / single-suite-run / non-vacuity suites.

### 1.7 CI `gates` job (`.github/workflows/pr.yaml`, only workflow file)
Order of steps (pr.yaml): checkout depth 0 (:41) -> PyYAML (:56) -> uv (:63) -> shellcheck download (:73) -> **skill-weight step** (:105-108: runs `skill-weight-selftest.sh` and `skill-weight.sh`) -> `make eval` (:120-121; 50 s per notes/ci-profile) -> gitleaks `go install` + scan (:142-) -> benchmark-currency (advisory :154) -> actionlint `go install` (:170-) -> `make selftests` then `make check-fast` (:201-218) -> install.sh e2e (:227-237) -> staleness mutation (:239-262) -> `make evidence` (:304-310) -> upload (:312-). Job env `EVIDENCE_RUN_ID` (:29-34). The other two jobs: `db` (Docker, path-filtered step, :329-402) and `scaffold` (:404-438).
- Runs per CI job (in `gates`): every glob suite once (via `make selftests`, :217); `make evidence` then ATTESTS them (no re-run) and mutation-baseline reads counts (no re-run) per the comments :264-299 and mutation-baseline.sh:67-74. Exceptions that DO run twice:
  - `skill-weight-selftest.sh` runs in the named step (pr.yaml:107) AND in `make selftests` (suite glob). `skill-weight.sh` runs at :108 AND as gate `skill-weight` in check-fast (evidence-record.sh:140).
  - `install.sh --verify` runs at :232 (inside the install step), :262 and again as gate `tcb-integrity` at `make evidence` (:304-310, POST_IDS).
  - `ratified-invariants` and `mutation-trend` execute only in `make evidence` (POST group), once.
- Suites are serial (concurrency 1) and gates are serial; only `lint` is parallel (<= 4, cgroup-capped).
- Arithmetic from the owner's numbers: the 7 named suites sum to 541-576 s (265-300 + 100 + 50 + 36 + 32 + 30 + 28), i.e. >= 9 of the ~18 min. notes/ci-profile-2026-11-27.md:7-14 (older run, before attest) split: evidence 592, check-fast+selftests 334, eval 50, secret 25. STATE.md:448 says `make selftests` 513 s in a container (a different host and date than the 541-576 s sum: not reconcilable by reading).

## 2. Existing machinery a content cache could build on, and what is only planned

Exists:
- `scripts/run-once.sh`: key = (id, canonical argv, `tree_id` = HEAD + `git diff HEAD --binary` + content of untracked files, run id, env-allowlist hash `ENV_SIG`, runner hash `RUNNER_SHA`); store = `.evidence/results.tsv` (a file in the workspace); callers = `evidence-record.sh` for every gate and suite (:260, :273, :417) and `mutation-baseline.sh` (`counts`). `tree_id` is whole-tree and contains HEAD, so a key built from it changes on EVERY commit (run-once.sh:281-290). MAX_AGE default 3600 s (:119). It deliberately refuses another run's line: pr.yaml:30-33 ("a stale results file ... a cache can never be attested") and the trust model (run-once.sh header :15-24).
- `git hash-object` already used for hashing (ENV_SIG, RUNNER_SHA: run-once.sh:166-167), sha256 helper (:257).
- `prod-new/TEMPLATE-DIGEST`: a content hash over the 40 files `stamp-template-provenance.sh` declares vendored (prod-new/TEMPLATE-DIGEST:1-5; scripts/template-digest.sh:17-25,33-40). The template has 176 tracked files (`git ls-files prod-new/template`), so the digest covers a subset, not the tree the suites copy.
- Fixtures that freeze a baseline by content: `scripts/tests/fixtures/{assemble-golden-d020897.txt,install.base.sh.txt,instantiate-template.base.sh.txt}`.
- `lint-parallel.sh`: no cache by decision (Makefile:56-60).
- `actions/cache`: NOT used anywhere (`grep actions/cache .github` empty). `actions/setup-go@v5` only in the `scaffold` job (pr.yaml:409); the `gates` job uses the runner's Go and `go install`s gitleaks (:144) and actionlint (:172) from source every run.
- `.prod/`: `.prod/evidence/*.json` are the uploaded records (pr.yaml:312-318); `.evidence/` and `.prod/evidence` are excluded from `tree_id` (run-once.sh:286). `.gitignore` ignores evidence records.

Planned only (not in this tree):
- `scripts/gate-run-cached.sh` on branch `ci/gate-cache` ("in progress"; the branch exists locally, `git branch -a`; no file by that name in this tree: grep over the repo finds the name only in `.wt/goal` notes). Plan text: notes/ci-profile-2026-11-27.md:55-71 (key = declared input files' content + command + tool versions + OS + wrapper hash; only PASS cached; zero-match input is an error; `verify` mode reruns on a hit and prints `CACHE LIE`; CI restores the cache dir via `actions/cache` keyed on the tree; PRs read it; default branch runs verify/uncached; shellcheck `xargs -P`). STATE.md:306 and :343 repeat "wire gate-run-cached", "CI under 1 minute (after attest: content cache + restore, split the slow suites)".
- Owner rule (notes/ci-profile:3-4, :55-58): under one minute, "cache results by content hash". brief-machine-rules.md:28 and :47: 15 s per package run.
- notes/swarm-orchestration-adopted.md:11 (inner check 15 s), :14-16 (one integration-train run of the full suite in the 2-CPU container; "full-suite runs per landed change < 1.0") - these are the consumers of a cheaper full suite; no cache item there.

## 3. Input sets, by suite

Legend: (a) small enumerable file set; (b) large tree; (c) wall-clock / randomness / network / host state. `Subj` = subject under test.

| Suite (file) | Reads (evidence) | Class |
|---|---|---|
| `scripts/tests/monorepo-root-selftest.sh` | the suite; `prod-new/modules/monorepo-root` (:17 `modsrc`, :49 cp -R); tar copies of `prod-new/modules/design-system` and `prod-new/modules/service-python` minus node_modules/dist/.venv (:50-52); `scripts/assemble.py` (:18); `make`, python3+PyYAML (:20-24); prints `make --version` (:23) and BRANCHES on it: `is381` / `"GNU Make 4"` (:1179, :1182, :1219, :1314); `pgrep -f "sleep $u"` host-process checks (:615-:682); timing bounds `el < 60` (:610), `el < 8` (:1268), `worst <= 30` (:1319). | (a)+(c): enumerable dirs, BUT the verdict depends on GNU make version (4.4.1 fixtures need extra timeouts, STATE.md:533) and on wall-clock bounds. Key must include `make --version` first line and python3 version; timing asserts mean a loaded runner can flip a verdict, so only a PASS can be cached, never a FAIL. |
| `scripts/tests/integration-train-selftest.sh` | the suite; `scripts/integration-train.py` (:23 `SCRIPT`, `TRAIN_SCRIPT` knob); system `git` (`REAL_GIT` :24; repos built with `git fast-import` :111, :525); python3; own heredoc helpers (`$S/helper.py`, `oracle.py`, `deliv.py`); real `fsync`/signals; `pgrep -f '[s]leep 29.37'` (:417). `SECTIONS=` and `ORC_N` knobs (:15-21) exist. | (a)+(c): two files + git/python versions; random ids use `$RANDOM` (1 hit) and `rng.uniform` jitter (:2503) but the oracle is seeded by `oracle.py` args (:1111); watchdog `CASE_TIMEOUT` 25 s (:218-229). Key = suite + integration-train.py + `git --version` + python3 version. |
| `prod-new/modules/db-postgres/scripts/tests/db-observability-selftest.sh` | the suite; the whole `prod-new/modules/db-postgres` tree (`$dbdir`, `$scripts`, `cp -R "$obs"`:796, `cp -R "$dbdir"`:813, :833); the REPO ROOT `Makefile` (:34 `makefile=$scripts/../../../../Makefile`, db-test recipe pin :1261) and `.github/workflows/pr.yaml` (:1364 `workflow=...`); `promtool` if on PATH else SKIP (:379-381, :895-916); python3 + PyYAML; fake `docker` (no real Docker). | (b)+(c)-ish: module tree + two repo-root files that are NOT in the module. PATH tool presence changes the case set (promtool), so the key must include `command -v promtool` + its version, and the recorded case count. Undeclared-read risk: the Makefile and pr.yaml reads are invisible if only the module dir is declared. |
| `scripts/tests/lint-parallel-selftest.sh` | the suite; `scripts/lint-parallel.sh` (:30 `subject`); real `shellcheck` for `t_real_*` cases or SKIP (:144 `have_real`); coreutils (:591 tool list); `pgrep`/`pkill` markers (:376, :435, :442, :481, :487); many `sleep`s (27 `sleep ` hits). | (c): host process table (pgrep -f on markers), shellcheck version/presence changes the case set (skips counted apart), timing watchdogs. Key = suite + lint-parallel.sh + `shellcheck --version` + `uname`; PASS only. |
| `scripts/tests/install-hosts-selftest.sh` | the suite; `rsync -a --exclude .git --exclude .wt "$root"/ "$S"/` of the WHOLE repo (:178; tar fallback :179); `scripts/tests/fixtures/install.base.sh.txt` (:180-182); `install.sh`; python3; `rsync` presence. | (b): whole repo. Key = tree hash of repo (minus `.git`, `.wt`) + rsync/tar choice irrelevant to verdict. Any change anywhere re-runs it. |
| `_shared/probes/acceptance-audit-selftest.sh` | the suite; the Makefile with the `acceptance-audit:` target: root Makefile if it has one, else `prod-new/template/Makefile` (:9-12); here the template one; `cp -R "$root/scripts/."` (:67), `cp -R "$root/."` whole template (:457); stub `go`; `make`; `git` (19 hits); `sleep 120 &` / `exec -a ... sleep 117` guard cases (:445-452) and `kill_tree`. | (b): `prod-new/template` tree (2.3 MB, 176 files). Plus (c) guard/pgrep timing. Key = template tree hash + `make`/`git` versions. |
| `_shared/probes/shard-selftest.sh` | the suite; `_shared/probes/verify-standard.sh` (:40-41; 6333 lines); real `go`, `git`, `python3` (:42-43); Go fixture module (:48-60); `go` shim logs `go test` calls (:46-50). | (c): Go toolchain version + `-race`/cgo/GOCACHE state + build timing; no network. Key = suite + verify-standard.sh + `go version` + `git --version` + python3 version + GOOS/GOARCH. |
| `scripts/tests/assemble-parity-selftest.sh` (inferred slow: 242 cases, 47 git, 11 cp -R) | `scripts/assemble.py` (:10), `scripts/instantiate-template.sh` (:11), `prod-new/modules/*` (:12), `prod-new/template` copied 3 times (:46, :55, :130), `scripts/tests/fixtures/instantiate-template.base.sh.txt` (:29) and `assemble-golden-d020897.txt`; umask cases (:449-459), directory modes. | (b): template tree + modules + 2 scripts + 2 fixtures. (c)-light: umask/filesystem modes of the runner. |
| `scripts/tests/template-workflow-pins-selftest.sh` (573 cases, 65 bash spawns) | the suite; `scripts/template-workflow-pins.sh` (:8); `prod-new/template/.github/workflows` (:9 `REAL`); a gitleaks line is text only. | (a): 1 gate + 1 workflows dir (small). Per-case cost = one `bash` spawn of the gate (573 cases). |
| `_shared/probes/probe-false-fail-selftest.sh` (266 cases, `go` x27, docker x17 are text) | the suite; `_shared/probes/verify-standard.sh` + helper probes; `go` required (:30) for registry fixtures and `go mod tidy` fixture text (:697-704). | (c): `go` version. Key = suite + probes dir + `go version`. |
| `scripts/tests/service-python-gates-selftest.sh` (109 cases, 60 `uv`) | the suite; `scripts/assemble.py` (:37, :117, :400); `prod-new/modules/service-python` (:24); `uv`: offline cache, else ONLINE with `timeout 60` (:166-170); fake `uv` on PATH for audit cases. | (c): network and the uv cache. Verdict can differ by whether the locked env could be built (case set changes). Key must include `uv --version`, the uv cache state (not hashable cheaply) or the cases recorded as run; otherwise not cacheable. |
| `scripts/tests/run-once-selftest.sh` (172 cases, 73 bash, 22 git) | the suite; `scripts/run-once.sh` (:18 copy), `scripts/mutation-baseline.sh` (:220 grep), `_shared/probes/check-registries.sh` (:278); git; `date` (2). | (a): 3 scripts. |
| `_shared/probes/single-suite-run-selftest.sh` (106 cases, 27 `go`) | the suite; verify-standard.sh; REAL `go` (:79-80, :114-124). | (c) as shard. |
| `scripts/tests/plan-dag-selftest.sh` (347 cases) | the suite; `scripts/plan-dag.py` (:8 `PD`); PyYAML optional; `ROOT` (:286). | (a). |
| `scripts/tests/evidence-record-selftest.sh` (85 cases, 56 bash) | the suite; `scripts/evidence-record.sh`, `scripts/run-once.sh`; cp -R of a scratch repo (:152). | (a). |

Rest of the suites: small shell + one probe each (acceptance-coverage, agents-budget, skills-static, etc.): by their lines (`wc -l` 48-250) and zero sleep/timeout/go markers they are class (a). Two gate-level wall-clock dependencies found (they matter to a cache of the GATES, not the suites):
- `check-registries.sh` computes "today" with `date -u` (`_shared/probes/check-registries.sh:71`): an `expires:` entry turns the gate red on a date change with no file change.
- `db-pin-check.sh` uses `date -u +%F` unless `DB_PIN_TODAY` is set (`prod-new/modules/db-postgres/scripts/db-pin-check.sh:136-137`); the lock goes WARN at 180 d and FAIL at 365 d after the `verified_utc` (selftest `db-pin-check-selftest.sh:96-104`). A cache key for gates `liability-registries` and `db-image-pin` must therefore carry the UTC date (or the nearest expiry).
- `tcb-integrity` (`install.sh --verify`) reads `CLAUDE_CONFIG_DIR`, i.e. host state outside the repo (run-once.sh ALLOW comment); not cacheable by repo content.

## 4. Where the seconds go (static)

### 4.1 `monorepo-root-selftest.sh` (490 cases; 265-300 s; 1427 lines)
Designed waits on GNU make 4.4.1 (limits are test hooks set inside the suite; defaults in `monorepo_check.py` are MAKE 20 s / PROBE 5 s, the suite resets them to those after each block, e.g. :1175, :1190, :1210, :1252, :1311):
- :609-612 timed-out question: `MONOREPO_QUESTION_TIMEOUT=2`, "4 questions x 2 s by design" (comment :610) = 8 s, 1 case.
- :651-659 nine `sigcase` calls + :664-682 spawn-window case: poll loops of 0.1 s steps (up to 6 s start wait and 2 s settle each) + `sleep 1` (:679); ESTIMATE 10-20 s total. Each runs in a new session and the poller waits for a `sleep 43.x` marker.
- :1174-1186 `never-converges`: limits 2 s; ~2 s (one control timeout) on 4.x. :1189-1192 `never-converges-plain`: "both controls time out, 15 s at 5 s limits" = 6 s at the 2 s limits used (comment :1184-1185). :1203-1216 two `comb-*` units: "each costs 6 s on 4.4.1" (comment :1198-1199) = 12 s, 2 cases.
- :1230-1245 shape loop: 3 includes x 3 verify variants + up to 2 "real verify" shapes, 3 s limits, unsettled includes wait out the list pass: ESTIMATE 3 s x (3-8) = 10-25 s (not determinable by reading which of the 11 shapes time out on 4.4.1).
- :1247-1252 hung probe: 1 s limits, >= 2 s. :1266-1270 list pass `$(shell sleep 30)` at PROBE 2 s: ~2 s (bound `el < 8`). :1299-1310 fake `make` hang modes `lhang`, `chang`, `qhang`, `nhang`: 1 + 1 + 4 + 1 s limits = ~7+ s. :1314-1319 (4.x only) FORCE'd include: 3 inspections "at about 5 s per inspection" (comment :1312-1313) = ~15 s. :1324-1331 generated makefile: `sleep 2` + `sleep 1` = 3 s. :902-910 fake make modes at 0.3 s limits, several `sleep` modes: ~2 s.
- ESTIMATE of designed waiting: 70-110 s, i.e. 25-40 % of 265-300 s. Not measurable here; the suite prints no per-section times.
Work: 62 `check` calls (each a python `monorepo_check.py` process that asks `make -q/-n` per unit), 34 `fresh` = `cp -R "$D"` of the assembled monorepo (design-system included), 22 `mk2` fixtures, 22 `five(...)` in-process python cases, 204 `make` mentions, one assembler run + 3 module copies at the top (:47-62). The remaining ~190 s is per-case process spawning and copying.
Changes that cut most without removing a case:
1. The 5 s PROBE / 20 s MAKE defaults are what a timed-out case waits for in the bash section; the python matrix already lowers them. Lower `MONOREPO_QUESTION_TIMEOUT` (hook exists, :609) and the in-process limits to the smallest value that still makes the fixture "time out" (cases assert "a timeout happened", e.g. :1305-1307 only compare the printed limit) - e.g. the 6 s/12 s `never-converges*`/`comb` blocks at 2 s limits become ~3 s/6 s at 1 s. Saves ESTIMATE 20-35 s. (Risk: the owner's note at :1313 says a loaded runner already flipped a 7 s bound once; a lower limit makes that likelier.)
2. Run the independent sections concurrently with the suite's own job control: sections `# ----` at :83, :112, :172, :190, :222, :277, :299, :363, :423, :488 each build their own `fresh`/`mk2` dir under `$tmp` (:55 `fresh() { cp -R "$D" "$tmp/c-$1"}`), so they share only the read-only assembled `$D`; `ok`/`bad` counters are the only shared state. The python matrix (:764-1350, one process) and the signal cases are independent of the others. On 2 CPUs this helps mostly where the time is sleeping (items 1 and the 15 s FORCE block).
3. Assemble once, copy: the module+design-system+service-python tree is assembled at :61 and the tar copies at :50-52; the 34 `cp -R "$D"` could be hardlink/`cp -al` copies or `git worktree`-style overlays (the tree is mutated per case, so only reflink/`cp -al` + replace-on-write). ESTIMATE saves < 10 s: the copy size is small compared to python start-ups.

### 4.2 `integration-train-selftest.sh` (584 cases; ~100 s; 2680 lines)
- Designed waits: `--verify-timeout 1` case (:413, "took about a second" :416); oracle hang scenarios use `--verify-timeout 2` and the hung verify `sleep 5` (:825, :867) - two named scenarios (:1043-1050, "One hang run ([c1] alone, 2 s)") plus whatever the generated ones draw; sigmid `--verify "...sleep 3"` (:1867) and `sleep 28.41` killed by signal (:432); delivery cases `TRAIN_TEST_UPDATEREF_TIMEOUT` 0.3-2 s, `BLOCKED_GIT_TIMEOUT` 0.1-3 s (:2351-2404, :2436), `time.sleep(1.3)` (:2194), `time.sleep(1.5)` (:2470); case watchdog `CASE_TIMEOUT` 25 s only fires on a hang. ESTIMATE of designed waiting: 20-35 s.
- Work: 99 `trn` calls (each: python3 -I start + a worktree + many `git` processes), the oracle (`ORC_N` default 8 generated + 9 fixed + 27 state cases, :1110-1118), the model table (:1121-1504, batches of 4 and 8, one failure per position), 61 `git` call sites. Per case: a clean worktree create and `git` subprocesses; repeated fixture: `quarantine`+`snap` around every `trn` (:200-205).
- Sections are independently selectable (`SECTIONS=`; names at :15-16, `if sec <name>` at :245, :507, :637, :772, :1121, :1505, :1585, :1647, :1676, :1693, :1720, :1740, :1789, :1887, :1903; sections `base` appears twice).
Changes: (1) run `SECTIONS=` groups as parallel jobs, each with its own `S` temp tree (already per-process via `mktemp -d`, :26); `oracle` and `table` (:772-1504, about 730 lines of the 2680) are pure functions of the tool and are the best split; (2) lower the hang-scenario `sleep 5`/`--verify-timeout 2` pair to 1 s/`sleep 3` (the case needs "a timeout happened"); (3) cache by section key = suite section text + `integration-train.py` + git/python versions.

### 4.3 `db-observability-selftest.sh` (~50 s; 1508 lines)
- Designed waits: one hung-docker case `DB_SCRAPE_BUDGET_S=2 DB_SCRAPE_CLEANUP_S=1`, fake docker sleeps `FAKE_HANG_S=120` (:1112-1118): ~3 s; mutant `sc_hang_short` HANGS=3 (:1339, :1118) ~3 s. Designed waiting ESTIMATE <= 10 s (<= 20 % of 50 s).
- Work: the suite prints its own per-section wall table (`sect` function :52-55; sections at :95, :788, :791, :895, :920, :1239, :1264, :1360). Most cost is mutant pairs: every mutant runs a paired unmutated control first (header :18-20, `vverdict` :1272-1280), and `srun` (:1033) forks the scrape script (bash + fake docker) per scenario; "runs are cached by script + environment + arguments" (header :14-15) already de-duplicates within the suite. Parity cases run in one python process (header :6-8). 25 `make` mentions, 20 python call sites.
- Changes: (1) the mutants (section "scrape-test mutants" :1264-1360 and "CI wiring" :1360-1503) are independent copies under `$tmp/mut/m$vn-*`: run in parallel (`vverdict` writes only its own copy; `CK`/`CR` arrays are the shared state, :1272); (2) share the paired control: `ctl="$tmp/mut/ctl-$base"` is created once per base (:1280) but its VERDICT is recomputed per mutant (control run per mutant): memoise by (control, fn) - the suite's own header says runs are cached by script+env+args, check whether the control runs hit it; (3) split `CI wiring` (reads pr.yaml :1364) from the module tests so a pr.yaml edit does not re-run the 50 s.

## 5. Design sketch for a content cache that fits what exists

```
KEY      sha256 of: suite bytes | each DECLARED input (path + content) | tool versions | key-version
         tool versions = first line of `make --version`, `git --version`, `python3 -V`, `go version`, `shellcheck --version`,
                         `uv --version`, `promtool --version` (only those the suite declares) | uname -sm | image id (/etc/os-release)
         plus UTC date for gates that read the clock (check-registries, db-image-pin) | scripts/run-once.sh blob (RUNNER_SHA)
DECLARE  a header line in every suite and gate script:  `# inputs: path path dir/ tree:prod-new/template tool:make tool:git clock:`
         (globs allowed, zero-match = error, like the planned gate-run-cached). A probe `inputs-declared.sh` in check-fast
         fails a suite with no header, a declared path that does not exist, and an undeclared path reference (see PROOF).
STORE    .prod/cache/<key>  = one TSV: key, suite, rc=0, count (case count), final line, duration_ms, utc, host sig.
         CI: actions/cache, key `suite-cache-${{ hashFiles('<all declared inputs>') }}-<image>`, restore-keys `suite-cache-`
         (entries are per-key files, so a partial restore is safe: each entry is looked up by its own key).
         Only exit 0 is written; a red is never stored. The default branch uses `--verify` (re-run every hit, `CACHE LIE` on a
         cached PASS that now fails) so the truth is recomputed once per merge.
HIT      prints `cached: <key12> from <utc> (<n> cases, <ms> ms)` on the suite's own line, never silent; writes a results.tsv line
         with a new `source=cached` column so `--attest` can say `cached` apart from `executed` (it must NOT reuse the existing
         attested path: run-once.sh header :15-24 and pr.yaml:30-33 forbid attesting another run's line). count is restored from
         the entry so mutation-baseline.sh:67-74 and the "count must never fall" rule keep working.
INVALIDATE any change of a declared byte, tool version line, date (clock-class), cache-key version, or the wrapper hash.
PROOF    (1) mutation per suite: change one byte of a declared input -> key changes -> suite runs (cheap: key computation only,
         one selftest case per suite family). (2) undeclared reads: the cheap feasible check is STATIC: grep each suite for path
         expressions ($here/ $root/ $mods/ $ROOT/ ../.. literal repo paths, `cp -R "$root`, `rsync "$root"`, `git ls-files`)
         and require every one to be covered by a declared input; a whole-root copy (install-hosts :178, acceptance-audit :457,
         db-observability :34/:1364 repo-root files) forces `tree:` or the explicit file. A file-access trace (strace/dtruss)
         is NOT feasible here: not on macOS dev hosts, ptrace availability on the runner unknown, and heavy. (3) the strongest
         dynamic proof that is cheap enough for a nightly: run the suite in a SPARSE COPY containing only the declared inputs;
         any undeclared read fails there (suites derive `here` from BASH_SOURCE, e.g. monorepo-root :10, so they run in a copy).
RISKS    class (c) suites: lint-parallel (pgrep/timing), monorepo-root (make version + timing), service-python-gates (network,
         uv cache), shard/single-suite-run/probe-false-fail (go toolchain), db-observability (promtool presence changes the
         case set), tcb-integrity (host config dir). A runner-image upgrade changes tool-version lines -> all keys miss once (safe).
         A suite reading the whole repo (install-hosts) re-runs on any change: it is a miss by construction, ~32 s.
```

Smallest first step toward a `gates` job under 5 minutes, with the arithmetic (inputs: owner's numbers; unknowns marked):
- Fixed floor that no suite cache touches: `make eval` 50 s + secret scan 25 s + `make check-fast` ~60 s (owner) + tool installs/`go install` x2 (UNMEASURED, notes/ci-profile "everything else 24 s") + install/evidence steps (UNMEASURED, small) ~= 160-180 s.
- Budget for suites on a PR: 300 - ~170 = ~130 s.
- Step 1 = wrap ONLY the suites in the cache keyed per section 5 (no gate wrapping yet), restoring from `actions/cache`. Class (a) heavy suites with few inputs - integration-train (100 s, key: suite + integration-train.py + git/python), monorepo-root (265-300 s, key: suite + 3 module dirs + assemble.py + make/python versions), db-observability (50 s, key: module + Makefile + pr.yaml) - are 415-450 s of the 541-576 s known suite time, and a PR that touches none of their inputs re-runs none. That leaves the 4 other named suites (lint-parallel 36, install-hosts 32 (tree key: misses on every PR), acceptance-audit 30 (template key), shard 28) = 126 s worst case, which fits the ~130 s budget only if the other ~45 suites (UNKNOWN total; the difference between the 18 min job and the known pieces suggests ~5 min) are also cached or cheap. So step 1 alone, on a PR that touches nothing the heavy suites read, lands at ~170 + (suites that miss). It reaches < 300 s only when the miss set is <= ~130 s: i.e. when the PR touches no template file (template-class suites install-hosts, acceptance-audit, assemble-parity, template-workflow-pins would miss) and no shared script. A PR touching `prod-new/template` re-runs those and stays above 5 minutes until the suites are also split (sections 4.1-4.3).
- Cold cache or touching `scripts/assemble.py`/`monorepo-root` -> misses monorepo-root (>= 265 s) alone -> over 5 minutes; so item 4.1.1+4.1.2 (cut designed waits, run sections in parallel) is the second step.

## 6. Numbers table

Cases from `benchmarks/mutation-baseline.md` unless marked. "Known wall" from the owner's list (CI image); "unknown" otherwise.

| Suite | Cases | Known wall | Class | Biggest cost driver | Cacheable |
|---|---|---|---|---|---|
| scripts/tests/monorepo-root-selftest.sh | 490 | 265-300 s | a + c | make-question timeouts (ESTIMATE 70-110 s designed) + ~190 s python/make spawns, 34 cp -R | yes, key: suite + monorepo-root, design-system, service-python module dirs + scripts/assemble.py + make/python versions; PASS only |
| scripts/tests/integration-train-selftest.sh | 584 | ~100 s | a + c | 99 train runs x git/python spawns; oracle + model table | yes, key: suite + scripts/integration-train.py + git/python versions |
| prod-new/modules/db-postgres/scripts/tests/db-observability-selftest.sh | not in baseline (prints its own `N ok`) | ~50 s | b + c | paired mutants (control + mutant runs), scrape-script forks | with key: module tree + root Makefile + pr.yaml + promtool presence/version + python3 |
| scripts/tests/lint-parallel-selftest.sh | 44 | ~36 s | c | sleeps/watchdogs (27 sleep sites), pgrep markers | only with shellcheck version + OS in key, PASS only; host process table is a dependency |
| scripts/tests/install-hosts-selftest.sh | 52 | ~32 s | b | rsync of the whole repo (:178) + installs | key = whole-tree hash (misses on any change) |
| _shared/probes/acceptance-audit-selftest.sh | 140 | ~30 s | b + c | cp -R template (:457), guard sleeps 117-120 s (killed), git init per case | key: prod-new/template tree + make/git versions |
| _shared/probes/shard-selftest.sh | 41 | ~28 s | c | real `go test` in fixture + verify-standard.sh runs | key: suite + verify-standard.sh + go/git/python versions |
| scripts/tests/assemble-parity-selftest.sh | 242 | unknown | b | 3 template copies + 47 git calls + assembler runs | key: template tree + modules + assemble.py + instantiate-template.sh + 2 fixtures |
| scripts/tests/template-workflow-pins-selftest.sh | 573 | unknown | a | 573 spawns of the pins gate (65 bash sites) | yes, key: suite + scripts/template-workflow-pins.sh + template workflows dir |
| _shared/probes/probe-false-fail-selftest.sh | 266 | unknown | c | go fixtures (registry) + verify-standard.sh | key adds `go version` |
| scripts/tests/service-python-gates-selftest.sh | 109 | unknown | c | uv online/offline env build, `timeout 60` (:169), assembles module 3+ times | no, unless uv version + cache state are in the key; network-dependent |
| scripts/tests/run-once-selftest.sh | 172 | unknown | a | 73 bash + 22 git spawns | yes, key: suite + run-once.sh + mutation-baseline.sh + check-registries.sh |
| _shared/probes/single-suite-run-selftest.sh | 106 | unknown | c | real `go test -race` runs (27 go sites) | key adds `go version`, cgo/gcc |
| scripts/tests/plan-dag-selftest.sh | 347 | unknown | a | one python process + 859 lines | yes, key: suite + scripts/plan-dag.py |
| scripts/tests/evidence-record-selftest.sh | 85 | unknown | a | 56 bash spawns, 13 git | yes, key: suite + evidence-record.sh + run-once.sh |
| remaining 37 suites (48-1014 lines) | 4658 total - (490+584+44+52+140+41+242+573+266+109+172+106+347+85=3251) = 1407 | unknown | a (mostly) | single probe + small fixtures; check-registries (1014 lines) and load-rows (838) are the largest | yes, per suite: suite + its probe |

## Not determined
- Per-suite wall times of the 45 suites not named by the owner, and the split of the 18-minute job between `make selftests`, `check-fast`, installs and `make evidence` after the attest redesign: no log of a run on this tree exists in the repo or notes (only the older run in notes/ci-profile-2026-11-27.md, before attest).
- Whether any suite besides `skill-weight-selftest.sh` appears twice in the `gates` job: checked pr.yaml run lines (:107, :121, :155, :217-218, :232, :262, :310); only skill-weight and `install.sh --verify` repeat; `make eval` runs `benchmarks/eval/*` selftests which are outside every suite glob (Makefile:234-239).
- Which of the 11 shapes in the monorepo-root shape loop (:1230-1245) time out on GNU make 4.4.1, and so the exact designed-wait total; no per-section timing exists for that suite (db-observability has one, `sect`, :52).
- Whether sections of `monorepo-root-selftest.sh` and `integration-train-selftest.sh` are in fact order-independent beyond the shared counters I read (hidden shared state in `$tmp`, e.g. the fake-make PATH edits `os.environ["PATH"] = ...` in the one python process :1296-1304, make the python matrix NOT parallel inside itself).
- Case count of `db-observability-selftest.sh` and the other module suites: not in `benchmarks/mutation-baseline.md`.
- Whether strace/ptrace is usable on the runner, and the runner image's `make`/`go`/`git`/`python3`/`rsync` versions beyond the owner's "make 4.4.1".
- `scripts/evidence-record.sh` line numbers in section 1.2 for the `--run`/`--attest` dispatch and the executed-path line (~:413-417) are from a truncated read of the second half of the file; the first-half citations (:133-277) were read in full.
