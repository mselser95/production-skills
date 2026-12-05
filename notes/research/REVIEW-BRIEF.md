# Stack expansion — per-module review brief (Opus, read-only)

You review ONE new prod-new module: the staged diff in `.wt/m-<id>`, which only adds `prod-new/modules/<id>/**`.
Context: `notes/research/<id>.md` is the research note, `notes/research/IMPL-BRIEF.md` is what the implementer
was asked, and `notes/research/BRIEF.md` is the taxonomy.

## Check adversarially

1. **Secure defaults are real, not just declared.** Pick the 2-3 most important claims (auth refused, TLS
   required, least privilege, dangerous commands denied, non-root) and PROVE one by running it in the module's
   pinned container.
2. **Pins.** Every image is pinned by digest. Re-resolve ONE digest yourself and confirm it matches. No release is
   younger than 7 days. No floating tag such as `latest` or a bare major.
3. **Non-vacuity.** Pick one rule from the static check that the selftest does NOT mutate, or mutate a real file
   in a scratch copy in a way the implementer did not, and see whether the check goes RED. A check that only
   greps for a key's presence and not its value is a finding.
4. **The tech's own validators actually run on the shipped files** (fmt/validate/lint/config-test, promtool
   check+test), and the README's claims match the files. Flag any claim with no mechanism behind it.
5. **Stays within its write-mask.** Nothing outside `prod-new/modules/<id>/`. No secrets in the tree, only
   `.example` files. gitleaks with the CI pin: `"$CLAUDE_JOB_DIR/tmp/gl-pinned/gitleaks" protect --staged`.
6. **Cost.** The selftest's wall time against the repo goal (each check < 15 s, the total < 1 min). Say what makes
   it slow and the cheapest fix.

## Rules

- Run everything in containers: `--rm --init --cpus 1 --pids-limit 800`, non-root where possible, under
  `timeout`. Clone from a `git bundle` plus the staged diff, never tar from macOS.
- Scratch goes in `$CLAUDE_JOB_DIR/tmp/rv-<id>/`; remove it, and leave the worktree exactly as found.
- HARD CAP 25 calls. Hand back ONCE, ≤ 14 lines: verdict OK or NO-OK, then BLOCKERS / WARNINGS / MISSING TESTS
  (file:line) / NOT VALIDATED, and say what you ran.
