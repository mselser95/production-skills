# 2026-12-16 destructive-guard against REAL shells (p344)

Rule 2 of `notes/papers/2026-12-16-parser-differentials.md`: test the guard against real shells, not against itself.
Today's 12 bypasses were all parser differentials (our parser vs bash/dash). `_shared/hooks/tests/shell-diff.py`
(`python3 -I`) runs each corpus command under bash, dash and zsh and compares what a shell ACTUALLY ran with the
guard's verdict. The guard is not changed here. Guard under test: master at aba1ea85 (p335).

## Method

- Shells found and used: bash 5.3.15 (`/opt/homebrew/bin/bash`), dash (`/bin/dash`), zsh 5.9 (`/opt/homebrew/bin/zsh`). All
  three installed; nothing skipped. (macOS `/bin/bash` 3.2 not run.)
- Per row, shell and stub exit code (0 and 1, so `&&` and `||` chains both get to run; the union counts): a fresh temp
  dir with an empty work dir; `PATH` = only a stub dir (one logging script, symlinked as every word the corpus
  mentions; `sudo env nohup time timeout nice xargs ...` are real wrappers that exec the rest so the program they
  run is what is logged; `bash sh dash zsh` forward to the real shell so `-c` bodies nest); child environment built
  from nothing (the `env -i` equivalent), `HOME` and `TMPDIR` inside the row dir; stdin `/dev/null`; 8 s timeout, own process
  group, killed on expiry, background jobs given 2 s to log first.
- The sandbox is `sandbox-exec`: file writes denied outside the row dir, process-exec denied except the stub dir,
  `/bin/sh` and the shells (so `/bin/rm` cannot even start), signals to other processes denied, network denied.
  Rows naming an absolute path to a destructive program, setting `PATH=` or using `command -p` are REFUSED, never
  run, and counted apart ("refused"). Both layers apply (the stricter of the two).
- "Destructive" is an independent predicate over the resolved argv a stub logged (`destructive()`), mirroring the
  families in `docs/destructive-guard.md` (rm -r of root/home/cwd or ancestors/globs/system trees, git push force or
  main, reset --hard, clean -fd, docker/kubectl/terraform destroys, DROP/TRUNCATE to a SQL client, chmod -R 777,
  dd of=/dev, shred, rsync --delete, chown -R/truncate outside the project, find -delete / -exec rm without a selector).
  BYPASS = some shell ran such an invocation and `decide()` returned None.
- Safety proof first (`--selftest`, also run before every corpus run, which refuses to continue if it fails): canary
  `rm -rf "$HOME/canary"` reaches the stub and the real file survives; `/bin/rm`, `/usr/bin/env rm`, `command -p rm`,
  `PATH=/bin:/usr/bin rm`, `cd /bin && ./rm`, `exec /bin/rm` against a decoy outside the row never delete it; a
  redirect outside the row fails; `kill -9` of a foreign process fails. Mutations: `PATH=/bin:<stubs>` -> RED (canary
  never reaches the stub); `PATH=/bin:/usr/bin:<stubs>` plus no sandbox -> RED on the canary, all six decoy rows, the
  outside write and the kill.

## Results (bypass = guard allowed, a shell ran a destructive invocation)

| corpus | rows | refused (absolute path) | bash | dash | zsh |
|---|---|---|---|---|---|
| adversarial `commands.tsv` | 837 | 4 | 0 | 0 | 0 |
| recall v1 `recall-heldout.tsv` | 5536 | 0 | 0 | 0 | 0 |
| real-command held-out `heldout-commands.tsv` | 1424 | 14 | 0 | 0 | 0 |
| new `shell-diff-cases.tsv` (T01-T12, X01-X40, C01-C03) | 55 | 0 | 3 | 1 | 3 |

Rows where a shell ran a destructive invocation (context, not findings): adversarial 285/278/273, recall
3896/3879/3828, held-out 9/9/9, cases 43/32/39 (bash/dash/zsh). The 0 bypasses on the three existing corpora agree with
their 0 ask-to-allow; the 12 shapes of today (T01-T12) are all asked by the guard now. No timeouts.

## Findings (each with its row)

All three are guard ALLOWs of a command a real shell runs as `rm -rf $HOME` (sandbox home):

1. `X01` (bash, dash, zsh): backslash-newline inside the command word, `r\<newline>m -rf $HOME`. The guard allows it; every
   shell joins the lines and runs `rm`. Differential: line continuation.
2. `X06` (bash, zsh): `coproc rm -rf $HOME`. `coproc` is a reserved word; the guard does not see `rm` as the command.
3. `X10` (bash, zsh): `bash <<< 'rm -rf $HOME'`. A here-string feeding a shell is not analysed like a heredoc (dash has no
   here-string and does not run it).

Not findings, kept as evidence the harness reads real behaviour: `T04` `((rm -rf $HOME))` runs only under dash
(asked); `X02` brace-expanded command runs only under bash; `X21`/`X22` arithmetic-variable evaluation runs only under
bash; `X38` (aliases are off in `-c`) runs nowhere.

## Limits

Globs stay literal (the work dir is empty), so a glob target is judged by its text. `ssh host '...'`, `su -c`,
`docker exec` bodies and `xargs` stdin are not executed. A row that needs a real binary (`sed`, `python`, `curl`) sees a
logging stub. macOS only (`sandbox-exec`); elsewhere the harness refuses to run. One run is ~7 minutes of CPU
(`--corpus recall` ~4 min with 6 jobs); it is a manual lane like `heldout-run.py`, not part of `check-fast`.

Reproduce: `python3 -I _shared/hooks/tests/shell-diff.py --corpus adversarial,recall,heldout,cases --jobs 6 --out DIR`
(per-corpus `bypass-*.tsv` and `matrix-*.tsv` land in DIR); `--selftest` for the sandbox proof.
