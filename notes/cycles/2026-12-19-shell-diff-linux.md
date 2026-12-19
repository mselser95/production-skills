# shell-diff on Linux (p403)

## Why
`_shared/hooks/tests/shell-diff.py` (p344) is the only check that runs the guard's corpora under REAL bash, dash and zsh. It hard-required
macOS `sandbox-exec` ("no sandbox-exec: refusing to run (fail closed)") and had no `*-selftest.sh`, which is the only shape the CI shards pick up
(`scripts/evidence-record.sh` globs `_shared/probes/*-selftest.sh` and `scripts/tests/*-selftest.sh`). So it never ran in CI.

## Design
- `pick_backend()` chooses once per process: macOS `sandbox-exec` if present (path and argv unchanged, byte-identical to before), else on Linux
  `bwrap`, else `unshare`+`mount`, else None -> the harness exits 2 "refusing to run (fail closed)". A tool that is installed but cannot START
  (probe of `bwrap --unshare-all ... true` / `unshare -rn --mount true`; unprivileged user namespaces can be off by policy) does not count.
- bwrap argv (`linux_argv`): `--unshare-all --die-with-parent --new-session`, read-only `/usr /bin /sbin /lib /lib32 /lib64 /libx32` (those that
  exist), private `/dev` and `/proc`, the stub dir read-only, the ROW dir (home, work, tmp, log) the ONLY writable bind, chdir into the row. No
  network (`--unshare-all` includes net), own pid namespace (foreign processes unreachable), the scratch parent is NOT mapped (decoys outside the row do not exist inside).
- unshare fallback: `unshare -r -n --mount --pid --fork --kill-child -- /bin/sh -c 'mount --make-rprivate / && mount --bind ROW ROW && mount -o remount,ro,bind / && exec shell'`
  (absolute `mount`: the sandbox PATH holds stubs only). Writable: the row bind (+ other mounts such as /dev/null, /tmp if it is its own mount).
- Selftest additions, Linux backends only: a write under `/usr` must fail, and `/proc/net/dev` inside the sandbox must list no interface but `lo`.
  The existing proofs run unchanged: canary rm reaches the stub, decoy `rm` by absolute path / PATH= / ./ / env cannot run or delete,
  write outside the row denied, `kill -9` of a foreign process denied, every family stub fires.
- `--argv-test`: unit test of the argv construction and backend choice (runs anywhere; the wrapper runs it first).
- `_shared/probes/shell-diff-selftest.sh` (sandbox half) and `shell-diff-cases-selftest.sh` (corpus half; split because one suite took 230 s under load): required shells present (else FAIL naming the apt packages), a sandbox exists (else FAIL with the reason, never skip),
  argv unit test, sandbox proof GREEN, the same proof with `--no-sandbox` must be RED, then the `cases` corpus against this repo's guard.
  The known-bypass list is a RATCHET: each row carries the sha256 of the guard it was recorded against and a reason; an unlisted bypass FAILS, and a listed row that no longer bypasses FAILS too (stale, delete it; proven by a selftest case and a mutation that ignores staleness -> RED). A different guard sha only prints a note. The corpus has 3 open guard bypasses with the repo's guard (sha256 b77b0148..., last touched aba1ea85, i.e. p352's base b6eca89d) (X01, X06, X10, in `notes/cycles/2026-12-16-guard-shell-diff.md`): they are listed in
  `_shared/hooks/tests/shell-diff-known-bypass.tsv`; any OTHER bypass fails the suite, a listed row that stops reproducing is a printed note (delete the row).
- Only `cases` runs in the wrapper (55 rows x 3 shells x 2 rc); the 5000-row `recall` corpus is a manual lane (~4 min).

## Proven on this Mac (Darwin)
- `shell-diff.py --selftest` GREEN after the change (macOS path untouched); `--argv-test` GREEN; `py_compile` clean.
- The wrappers GREEN; with the sandbox switched off (`--no-sandbox`, and a mutation of the Sandbox wrap) the proof goes RED.

## UNPROVEN (no Linux here)
Everything that executes the Linux backends: that bwrap's argv really starts bash/dash/zsh (zsh needs `/usr/share/zsh`, bound with /usr), that
`/proc/net/dev` shows only `lo`, that the unshare script's read-only remount succeeds in a user namespace with locked mounts, and the `/usr` write
check. The first CI run is the proof; if the selftest goes RED there it is the sandbox proof refusing, not a corpus finding. Known risk: ubuntu-24.04
restricts unprivileged user namespaces (AppArmor), which makes both backends unusable; the probe then falls through to "no sandbox" and the suite FAILS with that reason.

## CI packages (a human edits the workflow; this change does not touch `.github/**`)
ubuntu-latest has bash and (usually) dash as /bin/sh; zsh and bubblewrap are not guaranteed:
`sudo apt-get install -y zsh dash bubblewrap`, and on ubuntu-24.04 `sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`.
Without them the suite FAILS (not skips), naming the missing piece.

## Timing (Mac, cold, executed; host load averages varied 44 to 176 because ~10 agents share it)
Single suite before the split: 230 s (load 44). After the split, three runs each: sandbox half 180 s, 150 s, 117 s; corpus half 93 s, 41 s, 90 s
(load at starts 61, 108, 80-122). Weights are the medians (150, 90) with `time-budget.tsv` exception rows: both exceed the 60 s default and the sandbox half
exceeds 120 s under load (an unloaded selftest run is ~32 s, so ~65 s for the two it runs). Linux timing is UNMEASURED: CI is the evidence.

## Against the p352-stack guard
The same `cases` corpus against `git show 26f01392:_shared/hooks/destructive-guard.py` (sha256 654ca786...): BYPASS=0 for bash, dash and zsh, so X01, X06 and X10
no longer bypass there. When that guard lands, the ratchet goes red until the three rows are deleted: that is intended.
