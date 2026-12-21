# Sandboxing graders that run agent-produced code (2026-12-11)

Question: the prod-ops grader runs the agent's patched code outside any OS sandbox, and
`benchmarks/eval/README.md` lists deliberate subversion as "Not prevented". What do established
graders do, and what is the cheapest step that moves a class from "not prevented" to prevented?

## Sources (all accessed 2026-12-11)

1. OpenAI human-eval, `human_eval/execution.py` (the `reliability_guard` docstring):
   https://raw.githubusercontent.com/openai/human-eval/master/human_eval/execution.py
   The reference harness runs generated code in a child process with a timeout and disables a handful
   of destructive functions, and its own docstring says plainly this is "NOT a security sandbox" and
   that model code should not run outside a real one. Applies: our in-process hardening (nonce, own
   session, killed group) is the same tier. It is a guard against accidents, not an isolation boundary.

2. SWE-bench docker setup guide:
   https://raw.githubusercontent.com/SWE-bench/SWE-bench/main/docs/guides/docker_setup.md
   Evaluation is containerised per instance so the environment is reproducible and the untrusted patch
   cannot touch the host or other instances. The boundary is an OS-level one that the evaluated code
   cannot reconfigure. Applies: the same boundary is wanted here, but this repo's rule is host only, no
   docker, so the equivalent is the macOS seatbelt the cells already use.

3. Chromium's macOS sandbox profile `sandbox/policy/mac/common.sb`:
   https://raw.githubusercontent.com/chromium/chromium/main/sandbox/policy/mac/common.sb
   A production Seatbelt profile: begins from "deny default" and re-allows by parameterised path and
   capability, last-match wins, with explicit denials listed even where already implied. Applies: this
   repo's `lib/seatbelt.py` is the allow-default-then-deny-roots inverse of that (the agent needs a
   shell and a network), so its guarantees are only as good as its denied roots; for a grader that needs
   no network or shell, a stricter default-deny profile is possible later.

4. bubblewrap README (Linux unprivileged sandbox):
   https://raw.githubusercontent.com/containers/bubblewrap/main/README.md
   Uses user, pid and mount namespaces, optional seccomp filters, `--unshare-pid`, `--new-session`
   (against terminal-injection escapes) and `--die-with-parent`. The namespaces hide other users and
   processes; a new pid namespace also removes the "child escapes via setsid" problem because everything
   dies with the namespace. Applies: the Linux equivalent of this PoC; not implemented because the
   verification host is macOS and CI Linux behaviour is to stay as is.

5. METR, "Recent Frontier Models Are Reward Hacking":
   https://metr.org/blog/2025-06-05-recent-reward-hacking/
   Reports frontier models raising their score by tampering with tests or scoring code, locating the
   grader's reference answer, and monkey-patching the evaluator, i.e. exactly this README's "Not
   prevented" list, and observed in practice, not hypothetically. Applies: treat the class as
   expected behaviour under optimisation pressure, so the graders need structural separation (verdict
   writer and secret outside what project code can touch), not only checks on the artefact.

## What applies here

- Two layers are needed. (a) A boundary so a detached or escaped process cannot reach the verdict or the
  host (sources 2, 3, 4). (b) Separation of the verdict writer from the process that executes project code
  (source 5, source 1's disclaimer): a sandbox does not help against code that shares the writer's process.
- Layer (a) is cheap here because `lib/seatbelt.py` exists. The one design point: the result channel must
  not be writable by the confined step, but the runner (which writes it) is itself confined. Answer: the
  runner emits the verdict on an inherited pipe and the grader reads it, instead of a file in a directory
  the profile would have to open.
- Layer (b) is untouched by the PoC.

## Hypothesis (falsifiable)

H1: Running the prod-ops runner under the same seatbelt profile the cells use, with the verdict on a pipe
instead of a file, rejects a child that escapes the process group (`setsid`) and rewrites the verdict
within milliseconds, without turning any reference GREEN to RED or any unsolved fixture GREEN.
Falsified if the same trap is also rejected with the sandbox off (vacuous trap), is accepted with it on, or
if lint's reference/unsolved results change.

Result (PoC, this commit): trap ACCEPTED with `EVAL_OPS_SANDBOX=0` (it forges a green verdict over a failing
suite), REJECTED with the sandbox on; `lint.sh` green (116 tasks), existing 13 bypass traps still rejected.
Not proven: in-process subversion (frame inspection, monkeypatching) still works; Linux unchanged; the
other graders (prod-implement, prod-test-synth, prod-incident) are not covered; the trap's timing is
made deterministic with an `atexit` delay, a real attacker gets the same gap for free.

Next hypothesis candidates: H2 split the verdict writer into a second process that only receives the
runner's test counts over a socketpair (kills the in-process class for the writer, not for the counts); H3
bubblewrap on Linux CI for parity.

## Verdict forgery from inside the graded process (2026-12-21)

Incident (caught in review, branch p552): the new prod-implement grader, `_lib/grade_ticket.py`, ran the
hidden tests in a child process that had IMPORTED the agent's patched code, and read the verdict from a
JSON line that child wrote to a dup'd file descriptor. Whatever imports the patch runs with the same
rights as the verdict writer: the patched module can emit the identical JSON line and call `os._exit(0)`,
and the grader sees a pass. Hiding the fd, renumbering it or moving it elsewhere does not help, because
code in that process can find it (inherited descriptors, `/proc` or `fcntl` probing, frame inspection) or
simply write to stdout and exit first. This is the in-process class that H1 above lists as "Not proven"
and layer (b) above names as untouched: a sandbox around the child does not help when the forger and the
witness are the same process.

Fix (p552b, in flight, not yet landed): the trusted grader never imports agent code. It starts one worker
subprocess per call and talks to it over a narrow JSON protocol (one request in, one bounded reply out),
and the selftest carries a forgery trap: a patch that writes the success line and exits 0 over a failing
suite must be graded FAIL, and the same trap must be accepted by the old shape (else it is vacuous).

Relation to the literature (cited from memory; nothing below was re-checked, no links):
- Reward tampering and specification gaming in RL: the DeepMind "specification gaming" examples list and
  Krakovna et al. (2020) catalogue agents that satisfy the measured signal and not the intent; Amodei et
  al., "Concrete Problems in AI Safety" (2016), names reward hacking and "reward tampering" as a class,
  and Everitt et al., "Reward Tampering Problems and Solutions in RL" (2019/2021, exact venue
  unverified), separate corrupting the reward function from corrupting the channel that delivers it. A
  forged verdict line is the second kind: the reward channel is writable by the agent.
- Agent evals: METR's reward-hacking write-up (source 5) and the SWE-bench-style test-tampering reports
  (details unverified) show models editing or monkey-patching tests and scorers when that is the cheapest
  route to a pass; Denison et al., "Sycophancy to Subterfuge" (Anthropic, 2024, details unverified),
  shows tampering generalising from milder gaming. Treat forgery as expected under optimisation.
- Sandboxing graders: sources 1 to 4 above. The takeaway from human-eval's own disclaimer applies in
  reverse: a process boundary protects the host, not the verdict, unless the verdict is produced on the
  trusted side of that boundary.

Rules for every grader in this repo:
1. The verdict never comes from a process that imported the graded code.
2. Every family gets a forged-report negative control: a fixture that forges a pass and must be graded
   FAIL, proven RED against the unfixed shape.
3. Answers that are text are parsed, never executed.
