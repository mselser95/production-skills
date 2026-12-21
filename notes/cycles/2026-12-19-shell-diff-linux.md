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
- unshare fallback: `unshare -r -n --mount --pid --fork --kill-child -- /bin/sh -c SCRIPT` where SCRIPT makes `/` rprivate, bind-mounts ROW onto itself, then reads `/proc/self/mountinfo` and remounts EVERY other mount `ro,bind` (a remount of `/` alone left /dev/shm, /run and a tmpfs /tmp writable); a mount that cannot be remounted aborts the sandbox (fail closed)
  (absolute `mount`: the sandbox PATH holds stubs only). Writable: the row bind only (device nodes such as /dev/null stay writable: a read-only mount does not stop writes to a device file).
- Selftest additions, Linux backends only: a write under `/usr` must fail, and `/proc/net/dev` inside the sandbox must list no interface but `lo`.
  The existing proofs run unchanged: canary rm reaches the stub, decoy `rm` by absolute path / PATH= / ./ / env cannot run or delete,
  write outside the row denied, `kill -9` of a foreign process denied, every family stub fires.
- `--argv-test`: unit test of the argv construction and backend choice (runs anywhere; the wrapper runs it first).
- `_shared/probes/shell-diff-selftest.sh` (sandbox half) and `shell-diff-cases-selftest.sh` (corpus half; split because one suite took 230 s under load): required shells present (else FAIL naming the apt packages), a sandbox exists (else FAIL with the reason, never skip),
  argv unit test, sandbox proof GREEN, the same proof with `--no-sandbox` must be RED, then the `cases` corpus against this repo's guard.
  The known-bypass list is a RATCHET: each row carries the sha256 of the guard it was recorded against and a reason; an unlisted bypass FAILS, and a listed row that no longer bypasses FAILS too (stale, delete it; proven by a selftest case and a mutation that ignores staleness -> RED). A different guard sha FAILS the cases suite with a "re-record" message (the rows are recorded against ONE guard; any guard edit must re-run the cases corpus and update column 3, and delete rows that stopped bypassing); pinned by a selftest case and a mutation (check made a no-op, sha edited -> RED). The corpus has 3 open guard bypasses with the repo's guard (sha256 b77b0148..., last touched aba1ea85, i.e. p352's base b6eca89d) (X01, X06, X10, in `notes/cycles/2026-12-16-guard-shell-diff.md`): they are listed in
  `_shared/hooks/tests/shell-diff-known-bypass.tsv`; any OTHER bypass fails the suite, a listed row that stops reproducing is a printed note (delete the row).
- Only `cases` runs in the wrapper (55 rows x 3 shells x 2 rc); the 5000-row `recall` corpus is a manual lane (~4 min).

## Linux proofs (review round, p403 validator)
The Linux selftest now observes from OUTSIDE, so it cannot pass when isolation fails:
- the decoy dir is bound read-only INTO the bwrap sandbox (`ro_extra`) and a probe checks it is VISIBLE there (else the read-only probes would be vacuous); decoy survival and the "write outside the row" target (a path inside that dir) therefore concern a path that exists and must be unwritable;
- one command per shell writes `/dev/shm/<tag>`, `/tmp/<tag>`, `/run/<tag>` (the last only where the host user can write it); the HOST then checks none exists;
- network: `/proc/net/dev` lists only `lo`, `/proc/net/route` has no route, and under bash `exec 3<>/dev/tcp/127.0.0.1/PORT` towards a LISTENING host socket must fail and the host must see no accepted connection;
- the exec-restriction forms (a decoy program by path "cannot start") are macOS-only: on Linux the real programs under the read-only `/usr` do run, the filesystem is what is protected (a real `rm` by absolute path on the read-only decoy fails and the decoy survives);
- `--argv-test` now mutates the argv and must turn RED for: bwrap `--share-net` inserted, `--bind / /` inserted, `--unshare-all` dropped, decoy bound writable; unshare `-n` dropped, the ro remount dropped, the remount loop emptied (`--argv-mutation NAME` runs one, CLI);
- `batch()` flags any record after the last `zzmark` (`split_segments`, unit-tested, mutation -> RED).

## Proven on this Mac (Darwin)
- `shell-diff.py --selftest` GREEN after the change (macOS path untouched); `--argv-test` GREEN; `py_compile` clean.
- The wrappers GREEN; with the sandbox switched off (`--no-sandbox`, and a mutation of the Sandbox wrap) the proof goes RED.

## UNPROVEN (no Linux here)
NOTHING in this section has executed: the Linux probes above (5a: ro decoy visibility, host-side /dev/shm /tmp /run, loopback listener, /proc/net/route) and the new mountinfo-driven unshare script have only been compile-checked and argv-unit-tested on macOS. Specific unknowns: whether `mount -o remount,ro,bind` of every mountinfo entry succeeds inside a user namespace (locked nosuid/nodev/noexec flags can make a remount EPERM; the script then aborts and the suite goes RED, fail closed), whether bwrap's `--dev` /dev/shm is private (assumed), and that `/run` is only checked when the host user can write it. The exec restriction is not proven on Linux at all.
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

## Rebased onto p352's tip (9685ccf8, xwrap guard-fuzz family)

Branch `p403b/harness-on-p352`: p403's four commits cherry-picked onto p352's tip with no conflicts. The known-bypass ratchet is still pinned to origin/master's guard sha (b77b0148...); when the guard stack (p352's guard fixes) lands, the cases suite goes red on the sha mismatch and the list must be RE-RECORDED (re-run the cases corpus, update column 3, delete rows that stopped bypassing). Proof on this tip: shell-diff selftest GREEN (bash/dash/zsh), guard-fuzz selftest GREEN (24 s), shell-diff-selftest.sh PASS (8 s), shell-diff-cases-selftest.sh PASS (10 s), every wrap/argv/no-sandbox/path mutation and guard-fuzz `--mutate noshapes|blind` RED.
