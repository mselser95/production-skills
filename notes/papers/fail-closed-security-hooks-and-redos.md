# Fail-closed security hooks and ReDoS (2026-12-21)

Question: a pre-tool guard hook had a quadratic regex; on a real input it ran longer than the platform's hook timeout, and a
timeout could fail OPEN (the action proceeds unreviewed). What do the literature and practice say, and what do we test?

## Sources
Status marks what was checked. "(unverified)" means cited from memory, details not re-checked.
1. Saltzer, Schroeder, "The Protection of Information in Computer Systems", Proceedings of the IEEE 63(9), 1975.
   The design principles include **fail-safe defaults**: base access decisions on permission rather than exclusion, so a
   default of "no access" means a mistake in the mechanism refuses a legitimate use (reported at once) instead of allowing an
   illegitimate one (silent). Also **complete mediation**: every access is checked, so a path that skips the check on a timeout
   or crash is a hole in mediation. A guard's error state is part of its policy and has to be designed as "deny/ask".
2. Davis, Coghlan, Servant, Lee, "The Impact of Regular Expression Denial of Service (ReDoS) in Practice: an Empirical Study
   at the Ecosystem Scale", ESEC/FSE 2018. Superlinear regexes are common in npm and PyPI modules (a few percent of
   regex-using modules), most developers' tests never hit them, and the same regex behaves differently across engines, so a fix
   in one runtime is not a proof in another. Backtracking engines make cost depend on the input, not the pattern alone.
3. Wüstholz, Olivo, Heule, Dillig, "Static Detection of DoS Vulnerabilities in Programs that use Regular Expressions",
   TACAS 2017. Static analysis plus dynamic confirmation finds inputs that blow up matching in real programs. Lesson: the
   pattern alone does not say how bad it is; the surrounding code decides whether an attacker or a corpus row reaches it.
4. Crosby, Wallach, "Denial of Service via Algorithmic Complexity Attacks", USENIX Security 2003. The general class: an
   average-case-fast algorithm with a worst-case-slow input (hash tables, regexes, sorting). Covers pure-code loops, not only regexes.
5. Cox, "Regular Expression Matching Can Be Simple And Fast", 2007 (swtch.com/~rsc/regexp/regexp1.html). Thompson-style
   automata match in time linear in the input; backtracking (Perl, Python `re`) is exponential or polynomial in bad cases.
   Practical consequence: use a linear scan or a non-backtracking engine for untrusted or unbounded input.
6. Kirrage, Rathnayake, Thielecke, "Static Analysis for Regular Expression Denial-of-Service Attacks", NSS 2013 (unverified
   details beyond the title and venue). Names exponential and polynomial ambiguity as the two shapes; ours is the polynomial one.
7. Timeouts and fail-open middleware: CWE-636 "Not Failing Securely ('Failing Open')" and CWE-1333 "Inefficient Regular
   Expression Complexity" (MITRE CWE entries; titles from memory, ids (unverified)). Platform docs for hooks state a timeout
   after which the hook is killed; whether a killed hook blocks or allows is platform behaviour and must be read, not assumed.

## Repo facts this ties to
- The guard's pattern `[^\s...]+[ \t]*\([ \t]*\)[\s\S]*[{(]` is polynomial (quadratic): the unbounded `[\s\S]*` after a
  start that can begin at every position. A real 39k-character corpus row took 17.4 s. The hook timeout is 10 s. A killed hook
  can fail OPEN: the command then runs with no verdict. This is Davis's point (real data, not adversarial) and CWE-636.
- The fix applies three layers, each answering one source:
  (a) a linear scan replaces the regex (Cox: no backtracking, cost proportional to input);
  (b) a 50k-character input cap (Crosby: bound the worst case by bounding n);
  (c) a 4 s SIGALRM deadline plus clock checks inside loops, and every exception, including the alarm, maps to **ask**
  (Saltzer: the failure default is the safe state). The deadline is below the 10 s platform timeout, so our own verdict wins
  the race against the platform's kill.
- An independent validator ran master's guard on 500 nested `(`: it hung 30 s. The fixed guard answers **ask** at 4.06 s.
  Evidence that the bound is the deadline and holds on an input the author never wrote a test for.
- A timing sweep over the guard found quadratic loops in plain Python (not regexes) that only the deadline bounds. So a
  ReDoS lint is not enough: the control that covers all of it is the wall-clock deadline (Crosby's general class).

## What it means
- A hook has two outputs, a verdict and a time. Both must be bounded and the bound must produce the safe verdict.
- Removing one slow regex fixes one input. The deadline fixes the class, including code nobody has measured yet.
- Local seconds under load are not evidence of the platform budget; the deadline must leave margin (4 s of 10 s here).

## Recommendations (each testable)
1. Every hook has an internal deadline strictly below the platform timeout, with ask/deny on expiry, and a test that forces
   expiry (a stub that sleeps past the deadline) and asserts the verdict is ask and the exit is under the platform timeout.
2. Every exception path in a hook (parse error, OSError, MemoryError, alarm) maps to ask/deny: a test injects each and
   asserts no allow. A mutation that turns the catch-all into allow must turn this test RED.
3. An adversarial-input suite per hook: 500 nested `(`, one very long line, one 50k+ char row, long runs of whitespace and
   of a repeated delimiter; each must answer within the deadline plus a margin. Timing asserts use a ratio to the deadline,
   never an absolute second count from a loaded host.
4. Every input is capped before scanning, with a test that an over-cap input gets ask (not allow, not a hang).
5. A lint over hook sources rejects an unbounded `[\s\S]*` / `.*` after a repeatable group in `re` patterns unless a
   linear-time comment and test are cited; a corpus replay of real rows runs in CI and fails when any row exceeds a
   fraction (say half) of the deadline.
