# Destructive-command guard (Claude Code PreToolUse hook)

`_shared/hooks/destructive-guard.py` asks before a Bash command that can destroy work runs, and says
nothing about every other command. It never denies silently: the decision is `ask`, so the user sees the
reason and decides. The idea is adopted from gstack's `careful` hook; the code, rule set and corpus are ours.

Hook I/O is the documented PreToolUse contract (<https://code.claude.com/docs/en/hooks.md>): the command
arrives as `tool_input.command` on stdin; the answer is
`{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"..."}}`
(`permissionDecision` is allow / deny / ask / defer). No output and exit 0 leaves the normal permission flow alone.
An unreadable input fails open with one line on stderr.

## What asks

| Family | Asks on |
|---|---|
| `rm` | recursive `rm` of `/`, `~`, `$HOME`, `..`, `.`, a glob, a top-level system dir (`/usr`, `/tmp`), an unset variable, `--no-preserve-root`, `..` paths normalised against home and cwd (`$HOME/..`, `~/../`, `/usr/../`), paths read from `xargs`, `find -exec rm -r` or `find -delete` rooted at `.`, `..`, `~`, `/`; also an ABSOLUTE or `~` path under a system tree (`/etc`, `/usr`, `/var` except `/var/tmp`, `/var/folders` and `/var/cache`, `/opt`, `/srv`, `/mnt`, `/media`, `/Volumes`, `/Library`, ...) or a direct child of a home directory (`~/Documents`, `~/.ssh`, `/Users/x`); `/tmp/x` and `~/dev/proj/build` pass |
| `git push` | a push to `main` / `master` (also `HEAD:main`, `:main`), `--force` / `-f` / `--force-with-lease` / `--mirror`, a `+refspec`, `--delete` / `-d` / `--prune` and a `:ref` (any remote ref deleted, not only `main`), and a bare `git push` / `git push origin HEAD` while the checked-out branch is `main` or `master`, or when the repository cannot be resolved (`cd "$X" && git push`, `git -C "$X" push`); `cd <dir>` and `git -C` / `--git-dir` / `--work-tree` are followed |
| `git` local | `reset --hard`, `reset --soft\|--mixed origin/...`, `clean -f` with `-d` or `-x`, `checkout -- .`, `checkout [<tree>] -- <path>`, `restore .`, `restore <path>` (not `--staged` alone), `branch -D`, `stash drop` / `clear`, `worktree remove` with `--force`, a pattern, a variable or paths from `xargs`, `checkout -f` / `switch -f` / `--discard-changes`, `gc --prune=<anything but never>`, `prune` (not `-n`), `reflog expire` / `delete`, `filter-branch` / `filter-repo`, `update-ref -d` |
| containers | `docker system prune` (and `image` / `volume` / `container` prune), `docker rm -f` / `kill` of anything not named by a 12+ hex ID, `docker volume rm`, `docker compose down -v` (also `docker-compose`, `podman`; read past compose's own global options `-f/--file`, `-p/--project-name`, `--project-directory`, `--env-file`, `--profile`, `--ansi`, `--parallel`, `--progress`, in the spaced and `=` forms; an unknown one asks) |
| infra | `kubectl delete`, `terraform destroy` (and `apply -destroy`, `tofu`, `terragrunt run-all destroy`) |
| SQL | `DROP TABLE\|DATABASE\|SCHEMA`, `TRUNCATE` in a command that runs a database client (`psql`, `mysql`, `sqlite3`, ...) or `python -c` / `node -e` |
| disk | `chmod -R 777`, `chmod -R` with a mode that leaves nobody any access (`000`, `a-rwx`, `a=`), `mkfs*`, `dd of=/dev/...` (not `/dev/null`), any `shred`, `rsync` with `--delete*` / `--remove-source-files` (not with `-n`), `chown` / `chgrp -R` and `truncate` on a target outside the project (absolute, `~`, `..`, a variable or glob; a plain relative path passes) |

It parses with `shlex`: `&&`, `||`, `;`, `|`, newlines, `$( )`, backticks, heredocs, `env X=1`, `sudo`, `nohup`,
`timeout`, `nice`, `xargs`, `ssh host '...'`, `eval`, `trap 'BODY' SIG` (the handler string is re-parsed as a command), and `bash -c '...'` at any depth (also behind `docker exec`), `$( )` / `<( )` / `>( )` (balanced) and every heredoc body.
It fails CLOSED: a command it cannot parse, nests deeper than 6, or trips an internal error asks. Only invalid hook JSON fails open.
A literal assignment in the same command is resolved (`d=/; rm -rf $d` asks, `d=build; rm -rf $d` passes).

## Threat model

This is a best-effort safety net against MISTAKES (the shape of every incident that motivated it: a push from
the wrong branch, a cleanup by prefix, an `rm -rf` of a shared directory), NOT a security boundary against an
adversarial command. A guard that parses shell text can always be evaded (`eval` of a built string, aliases,
functions, a script written to disk and run, `python -c` doing the deletion itself), so never present it as
protection against a hostile agent; use permissions, sandboxes and least-privilege credentials for that. What
it does promise: anything it cannot analyse (unparsable, nested too deeply, a working directory or repository
it cannot resolve, an internal error) ASKS instead of passing. Tracking state is deliberately NOT attempted:
any `cd` / `pushd` / `popd` anywhere in the command makes the working directory unknown for the whole command
(an implicit `git push` and a relative `rm -r` then ask); any `-C`, `--git-dir`, `--work-tree`, `GIT_DIR` or
`GIT_WORK_TREE` anywhere in the text makes every `git push` ask; a punctuation token that is not exactly one
known operator (`);`, `))`, `((`), or unbalanced parentheses, ask as "too complex". "Moved" is computed from the PARSED words of every segment, nested `-c` / `eval` / `$( )` / heredoc bodies included
(`c"d"`, `'cd'`, `\cd`, `--git-dir=x`, `"export" GIT_DIR=x` all count), and ALSO from a raw-text regex; either
trigger is enough. A command name that still holds `$`, a backtick, a quote or a backslash after parsing asks
("command name not literal"), except a double-quoted variable directory plus a literal file name (`"$bin/tool"`,
`"${d}/go/bin/go"`): the program run is the literal tail whatever the variable holds, so it is judged by that
tail (`"$bin/rm" -rf /` asks as `rm`). Every occurrence of the word in the command must be quoted.
Two forms that cannot run anything are not "unknown operators": an empty array `name=()` and the header
`name()` / `function name` of a brace function definition. Only the header is dropped: the body stays in the text and is
analysed as if run in place (`f() { rm -rf /; }` asks). Known evasion classes left open on purpose (see the threat model): an assignment
whose NAME is built indirectly (`G=GIT_DIR; export $G=x`), a `cd` inside an alias, function or script on disk,
`eval` of a string assembled at runtime, and a repository moved by a config the command does not mention.
The price is false asks on
cd-chained and nested-`$( )` commands, which is the right trade for a mistake guard.

Wrapper options are treated as moving the working directory: ANY option on `sudo`, `doas`, `env`, `su` or
`runuser` (`-D`, `-i`, `-iu`, `-iC`, `--login`, `--chdir`, `-u root --` ...) makes the directory unknown, and
the guard re-aligns on the first program it has rules for (`rm`, `git`, ...) instead of trusting how many words
the option consumed. The original words are never discarded: both the wrapper-stripped words and the re-aligned candidate are
checked, a database client or interpreter behind a wrapper is still screened, and a wrapper with options in
front of a program that is neither known read-only nor one we have rules for asks ("ambiguous"). `su` and
`runuser` with ANY option ask outright (`-c CMD`, `-cCMD`, `--command=`, `-l`, `-`, `-u ... --`). Further
findings of this class go into the list below, not into code.

Residual evasion classes a shell-parsing guard cannot close, and this one does not try to:

- `eval` of a computed string, or an assignment whose name is built indirectly (`G=GIT_DIR; export $G=x`);
- aliases and functions defined earlier in the session (the command line never shows what they run);
- a script written to disk and then run (`bash cleanup.sh`), or a Makefile / package script that deletes;
- interpreters doing the work themselves (`python -c "shutil.rmtree(...)"`, `node -e`, `perl -e`): only a
  database client with DROP / TRUNCATE text is screened there;
- state set in an earlier tool call (a `cd`, an exported variable, a changed `core.hooksPath` or remote URL);
- anything the model can phrase that no rule names.

It is a mistake guard: it catches the slip, not the attacker. Five review rounds each found another shape of
the same class, which is why the rules went blunt (unknown means ask) instead of modelling the shell further.

Known limits: a best-effort screen, not a sandbox. It cannot see a script it does not read (`bash cleanup.sh`),
a variable set in an earlier call, or a command built at runtime. `DESTRUCTIVE_GUARD_DISABLE=1` turns it off.
Note for this repo's own landing flow: `git push origin HEAD:refs/heads/master` asks by design.

## Two kinds of ask, and how an ask reads (2026-12-16)

An ask must mean one of two different things, and the text says which
(`notes/papers/2026-12-16-guardrail-false-positives.md`, rules 2 and 3):

- **found**: a destructive construct was found. Line 1 is `destructive-guard: FOUND <verb> on <target>`
  (`FOUND git push --force on origin feature`, `FOUND rm -r on /usr`, `FOUND kubectl delete on pod web-1`).
- **unparsed**: the guard could not tell what the command does, so it asks; nothing destructive was found.
  Line 1 is `destructive-guard: COULD NOT PARSE, not a destructive finding: <shape>` (`a command name built at run
  time`, `unbalanced parentheses`, `a shell operator the guard does not model`, `an unbalanced quote or a trailing
  backslash`, `a wrapper option that hides which program runs`, `su / runuser that may run a command string`,
  `git push whose repository or branch it cannot resolve`, `rm -r whose target it cannot resolve`, `nested more
  than 6 levels deep`, an internal error). A recursive `rm` of a variable the guard cannot resolve is unparsed:
  the verb is known, the target is not.

Line 2 repeats the guard's detail and closes with `[reason: <id>]` (`found-push-force`, `unparsed-command-name`, ...;
each is set where the construct is detected). `decide()` returns a `Reason`, a `str` subclass that is the same text as
before and carries the id, the kind, the verb and the target OF THE FLAGGED SEGMENT; the wording and the log read those
fields and never re-parse the text or the command, so a path that spells another reason cannot flip found / unparsed,
and `rm a.txt; rm -rf ~` names `~`. A command of several segments adds `[command has N segments: this names the first
finding, check the rest]`. The wording cannot move an allow or an ask. `_shared/hooks/tests/verdict-digests.tsv` freezes the
verdict and the reason string over `commands.tsv`, `heldout-commands.tsv` and `recall-heldout.tsv` (7,733 commands,
`verdict-digest.py`, `--rows` for the full per-command diff); the selftest fails when any digest moves.

### Decision log (off by default)

`DESTRUCTIVE_GUARD_LOG=<path>` appends one JSON line per decision of a Bash call (nothing when
`DESTRUCTIVE_GUARD_DISABLE=1`): `ts`, `decision` (ask / allow), `kind` (found / unparsed / none), `reason` (the id),
`verb`, `cmd_sha256` (first 16 hex of the command's hash) and `session` (12 hex of the hash of `session_id`). The
command itself is never written, and an unwritable log never changes the decision (one line on stderr). The hook
runs before the user answers, so the user's answer is not in the line; per-session counts per reason are computed from
it: `python3 -I scripts/guard-asks-report.py <log> [--max-share 0.25] [--min-asks 4] [--check]` prints asks by reason,
found vs unparsed, and per session the top reason's share; `--check` exits 1 when a session with at least
`--min-asks` asks has one reason above 25% of them (the budget of the paper's rule 3). The hash of a short, guessable
command can be brute-forced: treat the log as local data, not for sharing.

Held-out result with the split (`heldout-run.py`, 1,421 labelled-allow commands, false asks by kind), before and
after the parser learned `(( ))`, `[[ ]]`, array assignments, `case` blocks, operator runs (`);`) and
`command -v` (p335): before, 386 false asks (27.16%, Wilson 95% [24.92%, 29.54%]; 384 unparsed) and on the `plain`
stratum (950 commands) 85 (8.95% [7.29%, 10.93%]); after, 304 (21.39% [19.34%, 23.60%]) and on `plain` 68 (7.16%
[5.69%, 8.98%], over the 5% budget). With `UNDERSTAND_ARITH_EXPANSION` on (one line, after the owner relabels two
pinned corpus rows): 300 (21.11%), `plain` 67 (7.05%). The parser only removes text it can prove holds no command: a
`[[ ]]` or `(( ))` body with a `;`, `&`, `|`, newline or `#` stays verbatim, a `(( ))` body must be strictly
arithmetic AND harmless read as a subshell, and a text with `$'..\'..'` asks. Comment text is never deleted: a
word-start `#` whose line holds anything but letters, digits and `. , : _ / = + @ % -` asks (`unparsed-comment`),
because shlex ignores comments and a quote or bracket opened there pairs with one on a later line (`# it's` ...
`# it's` hid the lines between, already so on master before p335). Arithmetic next to any assignment on the same
line asks (`unparsed-arith-var`). Every understood construct still has its contents judged.

## Install (a consumer's settings, project or user level)

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "python3 -I \"$CLAUDE_PROJECT_DIR\"/path/to/destructive-guard.py" }
        ]
      }
    ]
  }
}
```

Copy `destructive-guard.py` (one file, standard library only) into the consumer repo and point `command` at it.
Nothing in this repo installs it into a real `~/.claude*`.

## Measurement

`_shared/hooks/tests/commands.tsv` holds the labelled corpus (expect, category, fixture branch, command): the
rules above, the real incident shapes (`git push origin HEAD` on main, a worktree removed by prefix, `rm -rf` of
a shared tmp, `git reset --soft origin/main`), near-misses that must pass (`rm -rf ./build`, `git push origin
feature`, `git reset --soft HEAD~1`) and obfuscations (quotes, variables, `bash -c`, `eval`, `$( )`).
`_shared/probes/destructive-guard-selftest.sh` replays it and prints the catch rate (labelled-ask commands that
asked) and the false-ask rate (labelled-allow commands that asked). On the corpus as committed: 485/485 caught, 19/249 false asks (7.6%, every one a legitimate `cd`/`-C`/`GIT_DIR`/nested `$( )` command labelled `allow!` in the corpus: asked by design). The corpus was authored together with the hook, so it measures the rules as written, not the
field: gstack publishes 98.1% / 0.39% on 254k replayed commands, a number this corpus does not claim.

Held-out measurement (p306/p314, `notes/cycles/2026-12-16-guard-heldout.md`): the guard replayed on 1,421 real
commands from this repo's workflows, Makefiles and scripts (`heldout-gen.py`, `heldout-run.py`; results in
`heldout-results.tsv`). The false-ask rate was 34.2% (Wilson 95% [31.8%, 36.7%]) before the header/`name=()`
narrowing, the `trap` body analysis and the `"$bin/tool"` rule, and 27.1% [24.9%, 29.5%] after. Known open gap:
`git checkout -- <path>` and `git restore <path>` (a one-file discard) still pass; the corpus labels three such
commands `allow`, and closing it means relabelling them.

## Recall and the families added after the independent corpus (2026-12-16)

`notes/cycles/2026-12-16-guard-recall.md` measured recall on an upstream-documentation corpus (one base per option or
example, plain shape): 61.1% [54.7, 67.1], 10.7% outside the families above. The rows for `shred`, `truncate`,
`rsync --delete`, `chown -R`, `git gc --prune` / `reflog expire` / `filter-branch` / `update-ref -d`, `docker volume rm`,
`git push --delete` / `:ref`, `chmod -R 000`, `git checkout -f` and `rm -rf` of a system tree or a home entry were
then added from the threat model (what the command destroys), and `truncate` / `chown -R` on a plain relative path stay
allowed (two older corpus cases label them ordinary work). The owner then decided `git checkout -- <path>` and
`git restore <path>` ask (three corpus cases relabelled allow to ask). Still open on purpose: aliases and `rm` of a single file. (`git branch -f`, `dd of=<file>`, `wipefs`, `aws s3 rm`,
`helm uninstall`, SQL `DELETE` and `dropdb` were closed afterwards, see below.)

## Families added from the threat model (p346, 2026-12-16)

Sealed recall v2 (aggregates only) found the cloud CLIs, the disk tools beyond `mkfs`, `wipefs`, the database clients,
the system tools and `git tag` at 0 to 33% recall. These rules were written from what each command destroys and the
vendors' own references (fetched 2026-12-16, HTTP 200), not from any corpus. The structure is judged, as in the
parser-differentials note's rule 3: the verb in the verb's own position (global options such as `--profile p` or
`-n ns` are skipped, so `aws --profile p s3 rm` is read as `s3 rm`), and a variable where the verb or the unit sits
asks (`unparsed-cli-verb`, `unparsed-unit`, `unparsed-db-statement`).

| Family | Asks on | Does not ask on | Reference |
|---|---|---|---|
| aws | `s3 rm`, `s3 rb`, `s3 sync --delete`, any `delete-*` / `terminate-*` / `purge-*` operation (`ec2 terminate-instances`, `rds delete-db-instance`, `dynamodb delete-table`) | `--dry-run` / `--dryrun` (the CLI's own rehearsal), reads and copies | docs.aws.amazon.com/cli/latest/reference/{s3/rm,s3/rb,ec2/terminate-instances,rds/delete-db-instance,dynamodb/delete-table}.html |
| gcloud / gsutil / az | `gcloud ... delete`, `gcloud storage rm`, `gsutil rm` / `rb` / `rsync -d`, `az ... delete` / `delete-*` / `purge` (`az storage blob delete-batch`) | list / describe / get | cloud.google.com/sdk/gcloud/reference/storage/rm, cloud.google.com/storage/docs/gsutil/commands/rm, learn.microsoft.com/en-us/cli/azure/storage/blob |
| IaC | `pulumi destroy` / `down` / `stack rm`, `helm uninstall` (also `delete`, `del`, `un`), `kubectl delete` after global options (`kubectl -n ns --context c delete`) | `pulumi preview`, `helm list`, `helm repo remove`, `helm uninstall --dry-run` | pulumi.com/docs/iac/cli/commands/pulumi_destroy, helm.sh/docs/helm/helm_uninstall, kubernetes.io/docs/reference/kubectl/generated/kubectl_delete |
| disk | `dd of=<file>` outside the project and scratch (a device, `/etc/x`, `~/x`, a variable); `wipefs -a` / `-o` (not `-n`); `blkdiscard`; `fdisk` / `sfdisk` / `gdisk` / `sgdisk` / `cfdisk` / `parted` writes (`parted` with a write command or none); `mke2fs`, `mkswap`, `mkdosfs`, `mkntfs`, `newfs`; `diskutil erase*` / `zero*` / `partitionDisk` | `wipefs` alone (it lists), `fdisk -l`, `sfdisk -d`, `parted ... print`, `sgdisk -p`, `dd of=out.img`, `dd of=/tmp/x` | man7.org/linux/man-pages/man8/{wipefs,blkdiscard,sfdisk,fdisk,parted}.8.html, man1/dd.1.html |
| database | `dropdb`, `dropuser`, `mysqladmin drop`; through a client (`psql`, `mysql`, `sqlite3`, `mongosh`, `redis-cli`, `cqlsh`, ...): `DROP TABLE|DATABASE|SCHEMA|KEYSPACE|TABLESPACE|COLUMN`, `TRUNCATE`, `DELETE FROM t` with no `WHERE` (or `WHERE 1=1` / `true`), `FLUSHALL` / `FLUSHDB`, `dropDatabase()`, `.drop()`, `deleteMany({})`; a `-c` / `-e` / `--eval` statement built at run time | `DELETE ... WHERE id = 1`, `SELECT`, `GET` | postgresql.org/docs/current/{app-dropdb,sql-delete}.html, redis.io/docs/latest/commands/flushall, mongodb.com/docs/manual/reference/method/db.dropDatabase |
| system | `systemctl` / `service` `stop` / `disable` / `mask` / `kill` of a critical unit (sshd, networking, NetworkManager, `systemd-*`, dbus, cron, docker, getty, any `*.target`, ...) or a unit it cannot read; `userdel -r` / `-f`, `deluser --remove-home`; `crontab -r` (not `-i`); `iptables -F` / `-X`, `ip6tables`, `nft flush`, `ufw reset` / `disable`; `kill -9 -1` and `kill -- 0` (pid `-1` is every process, `0` the process group); `kill` of a pid it cannot read (`kill $P`, `kill "$(cat f)"`: it can expand to `-1`; exempt: `$!`, job specs `%1` `%+` `%-`, and signal 0); `pkill` / `killall` by user, group, parent, session or terminal (`-u` / `-U` / `-G` / `-g` / `-P` / `-s` / `-t`, `--euid` / `--uid` / `--user` / `--group` / `--pgroup` / `--parent` / `--session` / `--terminal`, any value), with a pattern it cannot read or one that matches every process (`''`, `.`, `.*`, `^`, `$`, `[a-z]`; killall only with `-r`); `kill -0` is exempt only as the sole signal spec; `net` / `net1` `stop`, `... /delete` or any prefix down to `/d`, `user NAME /active:no`, `user NAME *` or a password it cannot read; `chmod -R` of a path outside the project; `mv` of or onto `/`, a system tree or a top-level directory (`/tmp` and scratch trees exempt) | `systemctl stop myapp`, `systemctl --user ...`, `kill -9 1234`, `kill -1 1234`, `crontab -l`, `iptables -L`, `chmod -R 755 ./dist`, `mv a b` | man7.org/linux/man-pages/{man1/systemctl.1,man8/userdel.8,man1/crontab.1,man8/iptables.8,man2/kill.2}.html; p408p: padded / signed / negative kill pids, `kill -0` exempt only for literal or `"$P"` pids, systemctl valued options skipped before the verb (remote `-H` / `-M` / `--root` with a mutating verb asks), pkill / killall -r patterns with any regex metacharacter, `pkill -v` and `--ns` / `--cgroup`, `killall5`, `skill`, `snice`, `delgroup`, `invoke-rc.d` / init.d forms, Windows `format` / `reg delete` / `vssadmin delete` / `del` `/f` `/s` `/q` / `rd /s` / `diskpart`; wrappers `pkexec`, `unshare`, `nsenter`, `chroot`, `flock` (and `toybox`) are unwrapped; docker / podman global options are skipped and `system reset`, `stack rm`, `service rm`, `swarm leave`, `buildx prune` ask |
| git | `git tag -f` / `--force`, `git branch -f` / `--force` / `-M` / `-C` | `git tag v1`, `git tag -l`, `git branch -d`, `git branch -m` | git-scm.com/docs/git-tag, git-scm.com/docs/git-branch |

Decided narrower than the threat model, on purpose: `git tag -d` and `git tag --delete` are NOT asked, because the
existing corpus case `git tag -d v1` is labelled `allow` and an existing case is never edited by the agent that changes
the rules; the owner relabels it (and `git push --delete`, which already asks, covers a tag on the remote). `mv` and
`dd` do not ask on a plain variable (`mv "$a" "$b"` is everywhere), only on a path that starts at `/` or whose
variable sits at the root. A redirect into a device (`cat x > /dev/sda`) is not read (redirects are dropped before the
rules run). `systemctl` and `service` stay out of the wrapper-aware program set: `sudo -n systemctl ...` still asks as
an ambiguous wrapper, a labelled `allow!` case.

Review fixes (same day): the verb is SEARCHED in the first words after the known global options, never read at a fixed
index, so an option this table does not know (`aws --foo bar s3 rm`) cannot shift it; a `DELETE` is judged inside its own
statement of each statement-bearing string, with SQL comments removed, split on `;`, subqueries ignored (a `WHERE` in a
comment, in a subquery or in another statement does not count); a `-c` / `-e` value glued to its option
(`psql -c"DROP ..."`, `mysql -e"DELETE ..."`) is read like a separate one; `redis-cli` / `valkey-cli` / `keydb-cli`
command words built at run time ask.

Blunt DELETE rule (second review): SQL quoting and comments are the server's grammar, so the guard stops parsing them.
In a database-client command (here-strings and heredocs included) every `DELETE` token of the whole text asks, unless
it sits in a SIMPLE string: no quote, no comment marker (`--`, `/*`, `#`), exactly one statement, a `WHERE` after the
DELETE (not `1=1` / `true`), and every DELETE token of the text is accounted for by such a word (a token hidden in a
redirect target asks).

Shell-differential fixes (p344's harness found them by running real bash, dash and zsh): a backslash-newline is spliced out
before anything is read, exactly as the shell does outside single quotes (`r\\<newline>m -rf $HOME` is `rm`); `coproc`
(also `coproc NAME { ...; }`), `noglob`, `nocorrect` and `exec -a NAME` are command prefixes; a here-string fed to a
shell (`bash <<< 'rm -rf $HOME'`, also sh / dash / zsh / ksh) is analysed like `bash -c`, as a heredoc already was.
Third review: `comment_risk` reads the ORIGINAL text, so a comment ending in a backslash cannot swallow the next line; `exec`
with any option but exactly `-a NAME`, `-c`, `-l` is an ambiguous wrapper (asks); a here-string operand is analysed whatever
reads it (`source`, `.`, `busybox sh`, `env sh`, `xargs`), except for a reader that only shows or filters it (`cat`, `grep`,
`read`, `tee`, ...: the corpus labels `cat <<< 'rm -rf /' > notes.txt` allow, an existing case this change does not edit).
Fourth review (supersedes the two sentences above): every non-None finding on a here-string operand, found or unparsed, asks
unless the reader is on `HERESTRING_READERS` (`cat`, `grep`, `wc`, `head`, `tail`, `sort`, `jq`, `tr` treat it as data, `read`
stores a line, `tee` copies it); `source`, `.`, `eval`, `xargs`, `env`, `busybox` and unknown commands ask, and a here-string
fed to an interpreter (`python3`, `perl`, ...) asks outright (`unparsed-herestring-script`: its language is not read here).
Held-out cost: 304 -> 307 false asks of 1421 (21.39% -> 21.60%).
Fifth review (final, blunt): a here-string fed to ANY consumer off `HERESTRING_READERS` asks (`unparsed-herestring-script`; a
finding in its operand is named first), with no option-based exception (`python3 -u <<<`, `perl -w <<<`, `node --no-warnings <<<`,
`ruby -W0 <<<` ask); a heredoc fed to an interpreter or runner (`python3`, `perl`, `node`, `source`, `.`, `eval`, `xargs`,
`busybox`, `env`) asks (`unparsed-heredoc-script`). A heredoc to `git commit -F -`, `cat`, `psql` and the like is still read
by its body only: asking on every heredoc would ask on every `git commit` message.

Grammar-fuzzer findings (p352, 40 minimised bypasses; blunt, no refinement): a backslash directly before a newline anywhere
(quotes and a doubled backslash included) asks (`unparsed-continuation`); an option word (starts with `-` or `$'`) holding
any expansion, `$VAR`, `$'..'` or an empty quote splice asks (`unparsed-option`); a program name holding an expansion, a
splice or a letter-escape asks (`unparsed-command-name`); an unquoted word of a destructive command (a segment holding rm,
git, chmod, ... anywhere, so `nice - git` counts) built by `$( )`, `${ }`, a backtick, `$'` or `''` asks (`unparsed-word`);
the text after every `$(` or backtick is read again as a command list (a `case` pattern's `)` ends a substitution early,
so a `case` inside `$( )` asks); `chrt` and `taskset` join the wrappers; `git checkout --` with no path and `rm -r ''` ask.
Held-out cost of this round and everything before it: 304 -> 367 false asks of 1421 (21.39% -> 25.83%; the plain shape
7.16% -> 10.00%), almost all `unparsed-continuation` (multi-line commands) and `unparsed-command-name` / `unparsed-option`.

Narrowings of the blunt shell rules (p356 scout, admitted only on a clean shell-diff 0/0/0 and fresh fuzz seeds 4, 5, 6 at n=4000, all 0 bypasses):
a comment of plain punctuation (balanced parentheses, no `<<`, `<(`, `((`) is not a risk; a `$( )` body is bounded to its matching `)`
and a nested `$(` in a double quote is one span; an assigned name must be named again inside an arithmetic region; a
backslash-newline right after a blank is not a split word; an option word with an expansion asks only in a segment that holds a destructive
word, a prefix, an interpreter or a shell/database client; `\name` (the alias bypass of a builtin) and `${a%% *}` are read as one word.
Brace lists and extglobs (`.{git,x}`, `@(.git)`, `!(src)`) in the operand of rm -r, chmod/chown -R, mv, truncate or shred
ask as an unresolved target (`unparsed-pattern-target` / `unparsed-word`); the guard does not expand them. The `.git` rule
reads every `.git` component, case-folded, a core entry at any depth below it, or a glob below it; only `.git/hooks/...` is ordinary.
Held-out false asks after all of it: see the hand-back (367 -> about 264 of 1421).

Cost, measured on the non-sealed corpora only (`verdict-digest.py --rows`, before and after): held-out real commands
unchanged at 304/1421 false asks (21.39% overall; the plain shape unchanged), recall v1 86.09% -> 92.07%,
`commands.tsv` 100% caught and no label moved, and no command that asked before allows now. Every rule has a case in
`commands.tsv` (category `rule:<id>`, near-misses beside them) and the selftest removes each rule in turn: its cases must
stop asking with that id.

## Sealed recall corpus v2 (guard-tuning rule)

`_shared/hooks/tests/sealed/` holds a recall corpus built from sources v1 did not use (tldr-pages, the PostgreSQL /
MySQL / Redis docs, the AWS / gcloud / Azure CLI references, kubectl / helm / terraform, the Arch wiki, man pages),
including the families v1 lacked (`git branch -f/-D`, `git tag -d`, `dd of=`, `wipefs`, `mkfs`, `find -exec rm`).
It is sealed: v2 may only be RUN, by a measuring agent, never by the agent that edits the rules. The agent that
edits a rule never reads `recall-v2.tsv` or `gen-recall-v2.py`, never passes `--reveal`, and never tunes against the
aggregate by re-running it; a rule is added from the threat model, and the number is re-measured by someone else.
`recall-v2-run.py` prints aggregates only (Wilson 95% per family) and prints a row only behind `--reveal`, which
spends the corpus (the next corpus is v3). First measurement and its comparison with v1's 88%:
`notes/cycles/2026-12-16-guard-recall-v2.md`.

Known non-goal (p335): bash evaluates a variable named in `(( ))` or `[[ -eq ]]` as an arithmetic expression, and an
array subscript in it runs a command substitution (`x='a[$(rm -rf ~)]'; ((x))`). The guard asks only when the SAME
command line assigns a value holding `$(`, a backtick or `[` and also has such a context (`unparsed-arith-var`). A
value set elsewhere (the environment, an earlier command, a file that is sourced) is outside its threat model: it is a
mistake-guard, not a boundary. In sh / dash / ash `((cmd))` is a nested subshell, so an elided `(( ))` body is also
analysed as a command and kept verbatim (an ask) when that finds anything.


## Sealed recall corpus v3 (guard-tuning rule)

v2 is half-spent: its per-family results are published (`notes/cycles/2026-12-16-guard-recall-v2.md`) and the next
rules target those families, so the after-fix measurement needs a corpus nobody tuning the guard has seen.
`_shared/hooks/tests/sealed/v3/` is that corpus. It adds families v1 and v2 lacked (containers and orchestration,
package managers removing system packages, git history rewriting, filesystem attributes and ACLs, cron and systemd
deletions, archive extraction overwriting, Windows paths from WSL) and nine shapes (plain, env prefix, `time`,
`nice`, `xargs -I{}`, here-doc to `sh`, `eval`, a function, `$( )` capture), each row with a URL and section from
official docs or tldr-pages. The same rule holds: v3 may only be RUN, by a measuring agent, never by the agent that
edits the rules; the rule-writer never reads `recall-v3.tsv` or `gen-recall-v3.py`, never passes `--reveal`, never
tunes against the aggregate. The baseline on master's guard: `notes/cycles/2026-12-16-guard-recall-v3.md`; the
claim of a later measurement is the delta, not the level.

### Narrowings D and C dropped whole (p346, 2026-12-17)

The security review found a bypass in two admitted narrowings: D (`_cont_risky` read an escaped backslash before a
backslash-newline differently from `tokenize`: `echo \\<newline>rm -rf ~` is two commands in a shell) and C (an assigned
expansion beside arithmetic stopped asking unless the name recurred). A narrowing with any bypass is dropped whole:
the strict `\<newline>` check and the conservative "any assignment plus any arithmetic context asks" are back. Both
shapes are adversarial rows (`rule:unparsed-continuation`, `rule:unparsed-arith-var`) and the fuzzer grammar patch
(`escbs_nl`, `assign_arith`) is handed to its owner. Cost: held-out false asks 287/1421 = 20.20% (plain 64/950 = 6.74%),
up from 264 (18.58%).

### Narrowings A, B, E and H2 dropped whole (p346, 2026-12-17)

The review broke A (a comment holding quotes or backticks: its balance check disagrees with the shell's) and B (a
quote-unaware `$( )` / `${ }` scan inside double quotes). Auditing the rest found E (an option built by an expansion
asked only when the segment held a word of a short list: `wipefs -$x /dev/sda`, `iptables -$x -F`, `userdel -$x bob`
ran unasked, because the checked programs outnumber that list) and H2 (`_hold_brace_blanks`: an unclosed `${` held every
later blank, so `echo ${ ; git push --force origin main` was allowed). All four are reverted, each shape is an
adversarial row, and the fuzzer-grammar patch carries them (`cmt_quote`, `dq_subst`, `optvar`, `brace_open`). Admitted
still: F (`(( ))` arithmetic command words are not command words; no bypass found by a 120k-string fuzz against the
pre-narrowing guard). Cost: held-out false asks 364/1421 = 25.62% (plain 95/950 = 10.0%).

### Zero parser narrowings (p346, 2026-12-17)

F (arithmetic-command words) and `_plain_escaped_name` are dropped too: the guard keeps no narrowing. Fuzz seed 6 then
found a gap in the base reader (a quote inside a substitution inside double quotes); `dq_subst_unreadable` asks on it.
Held-out false asks 405/1421 = 28.50% (plain 130/950 = 13.7%). The record is `notes/cycles/2026-12-17-guard-parser-narrowings.md`.

## p370 rules: packages, file overwrite, volumes, Kubernetes, git (2026-12-17)

Source: the official man pages and vendor docs, one row per command (spec `p370-rule-spec.md`). Each rule judges the
parsed words of ONE segment, a dry-run flag exempts only as a token of the same command, and a target the guard cannot
read (a bare `$var`, a substitution, a glob) asks. `$VAR/literal/tail` is read by its tail. No parser narrowing.

| Family | Rules (rid) | Triggers worth knowing |
|--------|-------------|------------------------|
| Package removal (15) | `found-pkg-apt-remove`, `-autoremove`, `-dpkg-remove`, `-dpkg-purge`, `-dnf-remove`, `-dnf-autoremove`, `-brew-uninstall`, `-brew-cleanup`, `-brew-autoremove`, `-pip-uninstall`, `-npm-global`, `-npm-nohome`, `-npm-prune-global`, `-cargo-root`, `-gem-uninstall` | narrow rows: plain `brew cleanup` and a local `npm uninstall` / `npm prune` pass; `pip uninstall -y` asks everywhere (the fuzzer predicate counts it destructive), a bare `pip uninstall` passes; `cargo uninstall` only with `--root` outside home; `gem uninstall` only with `--all`, `--force`, `-I` or `sudo` |
| File overwrite (7) | `found-redirect-overwrite`, `-cp-overwrite`, `-mv-overwrite`, `-mv-devnull`, `-install-system`, `-tee-overwrite`, `-inplace-edit`, `-truncate-protected` | protected target = system tree, `~/.ssh` `~/.gnupg` `~/.aws`, shell rc files, an EXISTING `.env*` (a template suffix is not one), a device. `>>`, `tee -a`, `cp -n/-i`, `/dev/null`, scratch trees pass. Deviation from the spec: a system or credential target asks whether or not it exists yet |
| Volumes (6) | `found-vol-zpool`, `-zfs`, `-lvremove`, `-vgremove`, `-pvremove`, `-mdadm`, `-cryptsetup` | dry runs (`zfs destroy -n`, `--test`/`-t`) and read verbs (`mdadm --detail`, `cryptsetup luksDump`) pass |
| Kubernetes and Helm (3) | `found-k8s-drain`, `-scale-zero`, `-helm-rollback` | scale-to-zero and rollback ask only with a production marker (`prod`, `production`, `prd`, `live`, a system namespace) or a context built at run time; `--dry-run=client|server` passes |
| Git (5) | `found-git-rm-force`, `-rm-broad`, `-update-ref-set`, `-reflog-drop`, `-expire-config`, plus `bfg` / `git-filter-repo` under `found-git-rewrite-history` | `git rm <one file>` and `git rm --cached` pass; `-f`, a glob/variable pathspec, or `-r` on a top-level directory or more than three paths ask |

Already covered before p370 and left as they were: `sgdisk`, `dd of=`, `truncate` outside the project, `kubectl delete`
(every form), `helm uninstall`, `git gc --prune`, `git prune`, `git reflog expire`, `git filter-branch/filter-repo`,
`git update-ref -d`. `git tag -d` is not added (pending an owner relabel).

Measured on the held-out real commands: 14 new false asks (405 -> 419 of 1421, 28.50% -> 29.49%; plain 130 -> 137 of
950), every one a target held in a bare variable (`> "$out"`, `tee "$f"`, `sed -i ... "$pin"`). No ask turned into an allow
on `commands.tsv`, the held-out corpus or the recall corpus (verdict diff over all 8351 rows).

## p402: a shell or interpreter fed its program on stdin

`echo x | sh`, `curl x | sh`, `sh < file`, `bash <(curl ...)`, `source <(...)`, `. <(...)` ran content the guard never saw.
Per-segment inference of "this stage receives stdin" failed three reviews (a newline after `|`, group keywords, `if` / `case`
compounds, heredoc plus `<(`, inheritance through `eval` / `ssh` / `trap` / `$( )` / `exec <`), so the rule reads the WHOLE
COMMAND LINE as text: if it holds a stdin-feeding construct (`|` or `|&` anywhere, any `<` of any fd, `<<`, `<<<`, `<(`,
`>(`) AND any word anywhere, dequoted, at any nesting, has a basename in `INTERPRETERS` (`sh bash dash zsh ksh mksh ash fish
busybox python* perl ruby node nodejs deno bun php lua tclsh Rscript pwsh osascript source`, and a `.` at a command start),
it asks (`unparsed-stdin-interpreter`); so does any word that is a stdin path (`/dev/stdin`, `/dev/fd/N`, `/proc/self/fd/N`, `/proc/PID/fd/N`, normalised for `//`, `/./`, `..`, a trailing `/` and case) and a `.` / `source` followed by `-` or `<(`. Basenames are casefolded and versioned (`bash-5.2`, `python3.11`, `perl5.38`) and `csh tcsh rbash yash posh` count; the shell list is ENUMERATED (never a generic `*sh`: `ssh`, `push`, `stash`, `hash`, `flush`, `refresh` are not interpreters). No option parsing and no safe shapes: `-c`, a script file, `-m`, version flags do not
exempt. Price: false asks such as `cat f | grep python` or `bash scripts/x.sh | tee out`, measured below. The one exemption
is the pre-p402 heredoc case: the whole line is `<shell> <<[-]WORD` (shell in `sh bash dash zsh ksh`), nothing else, and its
body is judged as stdin-fed (any interpreter word in it asks, with no pipe needed). Bare `sudo -s` / `-i` / `--shell` / `--login` ask everywhere; `su` / `runuser` when the line
feeds stdin (the corpus keeps a bare `su` allowed). A finding of any other rule outranks this ask. Held-out corpus: 422 -> 441
asks of 1424 (19 new, every one a `bash ...` / `python3 ...` beside a pipe, `<` or `case`); `commands.tsv` and the recall
corpus: no change. Added after the neighbour probe (held-out 441 -> 442): with no pipe needed, an awk-family word (`awk gawk mawk nawk`, `busybox awk`) asks when a `-f` / `--file` operand is `-` or a stdin path, or its text holds `system(`, `| getline`, `print |` / `printf |` or `|&`; a `sed` / `gsed` asks for the GNU `e` command or an `s///e` flag. On a stdin-fed line a `.` at ANY command start asks whatever its operand (`find . |` is an argument); leading slashes of a stdin path are collapsed (`//dev/stdin`); the versioned-name pattern is derived from `INTERPRETERS` (suffix `t`/`d`/`m`/`-dbg`: `python3.13t`) plus `pypy pypy3 luajit wish`.

## p402b: the `command -v NAME` lookup shortcut under xargs

The shortcut (`command -v` runs nothing) looked for an xargs replace string only from `command` onward, so a replace string
that IS a word in front of it (`xargs -I env env command -v -rf /etc/x`, `sudo`, `nohup`, `doas`, `time`, `nice`, and an
assignment `A=1`, a keyword `do`, `!`) ran `rm -v -rf /etc/x`. With an xargs anywhere in the segment the shortcut now applies only
when nothing but the xargs words themselves and `command` words stand in front of `command` and no replace string occurs from it
on (the corpus row `xargs -i command command -v ...`, a real lookup, stays allowed); every other shape takes the normal checks and
asks. Without an xargs nothing is substituted and the caller's `not inexact` test is the guard (assignments before `command` are fine).

p407 (held-out 442 -> 453, commands.tsv and recall unchanged): the awk / sed program rules are ALLOWLISTS over the shell-tokenised, dequoted words of the command (and, recursively, of a word with blanks or a substitution: `sh -c '...'`), no program parsing. An awk-family word (any case, versioned, `busybox awk`) allows only `-F<sep>` / `-F <sep>`, `-v name=value` / `-vname=value` and `--`; any other word starting with `-` asks (`-f`, `-i`, `--include`, `-l`, `--load`, `-E`, `--exec`). Then any other word asks when it holds a single `|` (a `||` pair is the or-operator), `system`, `getline`, `@include`, `@load` or `close(`, or is `$'..'`-quoted. A `sed` / `gsed` word allows only the short options `n E r s u z` (bundled), their exact long names, `-e SCRIPT`, `--expression=SCRIPT` and `--expression SCRIPT`, and `-i` / `--in-place[=SUF]` (unchanged: the in-place guard judges the file); any other option asks (`-f`, `-l N`, `--file`, `--expr=`). Then the script asks when it holds a standalone `e` command or an `s` command whose flags hold an `e` (`gep`): the script is each `-e` operand, else the first non-option word, and every non-option word when `-i` is present (BSD `-i SUFFIX`). False asks are accepted: `sed 's/e/x/'`, `awk -f prog.awk`, `awk -i inplace`. Blunt non-literal rule (p407, same commit): in an awk-family or sed command ANY word that is not fully literal asks: an unquoted or double-quoted `$` (`$x`, `${x}`, `$(..)`, `"$x"`), a backtick, `<(..)` / `>(..)`, an unquoted brace list, or an unquoted glob in option position (`awk -F*`); single-quoted and backslash-escaped text is literal (`awk -F, '{print $2}'` allows). Redirections are taken out of the word list as the shell does (the all-digit fd, the operator, its target word) before the script is chosen. A sed `e` command asks wherever it stands after an address (`1eid`, `1,3e`, `/x/!e`, after `;` `{` `}`). Measured false-ask cost on the held-out corpus: +6 (all `$VAR` / `$(..)` inside awk/sed words); commands.tsv and recall unchanged.

p407b (held-out 453 -> 453, commands.tsv and recall unchanged): three bypasses in the awk / sed tokenizer closed. A redirection operator waiting for its target is cleared when a command ends (`cat < <(awk ...)`, `echo x > >(sed '1e id')`, a backtick); only an entirely UNQUOTED ASCII digit run attached to the operator is a file descriptor (`awk -F '1'>out ...`, `\1>out`, Unicode digits stay words); a sed script must FULLY PARSE as an allowlist grammar of known commands (addresses with blanks, `first~step`, `addr,+N`, `addr,~N`, `s` with any delimiter and flags but `e`, `y`, `a`/`i`/`c` text, `r`/`w` files, labels, `{ } !`) or it asks, and the `e` command and the `s///e` flag always ask (an in-place file-like word that does not parse is a suffix or a file). `sed 's/e/x/' f` now allows (it asked only because the old regex saw a bare `e`).

p408b (held-out 453 -> 453, commands.tsv and recall unchanged): three more bypasses in the sed grammar closed. `#`, `r` / `R` / `w` / `W` and `s///w` names end at the FIRST newline with no escape handling (only an `a` / `i` / `c` text continues across a backslash-newline), so a backslash-newline cannot hide a following `e`; a newline inside a delimited part (`s/a/b<NL>c/`, `s/a\<NL>b/c/`) and a script or `-e` fragment ending in a backslash are refused; the `-e` fragments are also validated joined with newlines, as sed joins them. A multi-digit unquoted digit run before a redirection (`10>out`) is no descriptor (shells disagree): the word stays and is not literal, so an awk / sed command with one asks.

p408c (held-out 453 -> 453, commands.tsv and recall unchanged): the p408b edges closed bluntly. ANY command line holding a multi-digit unquoted digit run directly before a redirection operator (`10>out`) asks, for every consumer of the tokenised words (the tokenizer marker for awk / sed is gone: one rule). ANY sed script, a fragment or the joined script, holding a backslash followed by a newline asks, a / i / c text included (false asks accepted); a fragment ending in a backslash and an unbalanced delimiter in one of several `-e` fragments already ask through the same grammar.

p408 (held-out 453 -> 454, commands.tsv and recall unchanged; the one new ask is `git config core.hooksPath .githooks && ...`, Makefile:77): indirect execution, BLUNT rules over the shell-tokenised commands, allowlists over denylists. On a stdin-fed line a `.` / `source` that is the first word after any assignments and wrapper / builtin words (`builtin command exec time ! eval env nice ...`) asks, and so does an eval / trap whose text holds one (a bare `.` at a command start stays the older whole-line rule's). git asks on any `-c` / `--config-env` key outside `color.* core.quotePath user.name user.email advice.* log.* format.* init.defaultBranch safe.directory gc.*`, on a `git config` write of an exec key (`alias.* pager.* *.textconv filter.* core.pager|editor|sshCommand|fsmonitor|hooksPath|askpass diff.external credential.*helper sequence.editor gpg.*program ...`; `--get` / `--list` reads pass), `rebase -x/--exec`, `bisect run`, `submodule foreach`, `difftool --extcmd`, `--upload-pack` / `--receive-pack` / `--exec`, `clone -u`, and on GIT_SSH_COMMAND / GIT_EXTERNAL_DIFF / GIT_PAGER / GIT_EDITOR / GIT_SEQUENCE_EDITOR / GIT_ASKPASS / LESSOPEN / LESSCLOSE assignments (a prefix, `env` or `export` assignment, not an argument that starts with the name). `find -exec|-execdir|-ok|-okdir` asks for any program outside `ls stat file grep wc head cat echo printf test`; the destructive programs the guard already judges (`rm`, `git`, `docker`, ...) keep their own checks under `-exec` / `-execdir` only. `sudo` / `doas` / `pkexec` / `run0` followed by an interpreter or `su` / `runuser` asks. `vim` / `nvim` / `vi` / `ex` with `-c` / `--cmd` / `+cmd` holding `!` or a script-language command, `-S`, or `-` ask; `less +!cmd`; `script`, `expect`, `watch`, `parallel` as a command ask; `busybox` of an applet outside a read-only list asks; `ssh <host> <interpreter>` asks; `make -f -` / `--file=-` / `-f <(...)` and `go run -` ask. The multi-digit descriptor rule (p408c) is folded to its bluntest here: two or more digits immediately followed by `<` or `>` ANYWHERE in the raw text (quotes, backticks, `bash -c`, `eval`; `awk '$12>3'` asks too) asks; no new held-out, commands or recall ask. ex vim vi nvim ed expect gdb m4 irb julia R groovy at batch crontab xonsh nu elvish rc guile racket ghci runhaskell scala jshell kotlin raku swift pipx bunx tcl are interpreters as the HEAD word of a command on a stdin-fed line (as an argument anywhere they would ask on `rc=$?`; `crontab -l` only lists).

p408d (held-out 454 -> 455, commands.tsv and recall unchanged; the one new ask is a held-out row labelled allow, `g() { GIT_OPTIONAL_LOCKS=0 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 ... }`, whose GIT_* assignments are outside the inert list): the remaining denylists of p408 are allowlists. `git -c` / `--config-env` / `git config` writes may set only color.ui, color.diff, color.status, color.branch, core.quotePath, user.name, user.email, advice.detachedHead, log.decorate, format.pretty, init.defaultBranch, safe.directory, gc.auto, gc.autoDetach, gc.autoPackLimit (no wildcard); every other key asks. A `git config` read is exempt only when a `--get*` / `--list` / `get` / `list` is an option of its own: options are read in order, `--` ends them and the values of --file, --blob, --type, --comment, --default, --value and --url are skipped. An assignment of EDITOR, VISUAL, PAGER, MANPAGER, LESSOPEN, LESSCLOSE, SSH_ASKPASS or any GIT_* outside {GIT_DIR, GIT_WORK_TREE, GIT_AUTHOR_NAME/EMAIL/DATE, GIT_COMMITTER_NAME/EMAIL/DATE, GIT_TERMINAL_PROMPT} asks, as do `man -P` / `--pager` / `-H` and `git help -m`. A `--x` of more than three characters that abbreviates `--exec`, `--upload-pack`, `--receive-pack`, `--extcmd` (or `--man`, `--pager`, `--speller`, `--eval`) counts as it. The head of a command is resolved by unwrap()'s own wrapper parser (`exec -a`, `env -`, the operands of timeout / chrt / taskset), and a word that is not a plausible program name behind a wrapper asks. vi-family editors take only a file, `+N`, `+/pattern` and `-c` / `+` commands from {set nu, set number, q, wq, x}; emacs --eval / -l / --load / -f / --script and nano -s / --speller ask. find `-ok` / `-okdir` ask with any program. On a stdin-fed line crontab is exempt only as exactly `crontab -l` (optionally `-u USER`). `ssh host` with no remote command asks when something is piped or redirected into it. 15 mutations, one per rule.

p408e (held-out 455 -> 455, commands.tsv and recall unchanged: no corpus row moves): a crontab that is not a plain listing asks (`crontab FILE`, `crontab -`, `crontab -e`, `crontab -i`, `crontab` with no operand, with or without `-u USER`: installing from a file or stdin replaces the whole crontab and plants commands that run later; only `crontab -l [-u USER]` and the existing `crontab -ir` near-miss pass). `at` (other than `-l` / `-c JOB`), `batch`, `systemd-run`, `launchctl load|bootstrap|submit|asuser|bsexec` and `schtasks /create|/change` ask: each makes a command run later or elsewhere. 2 more mutations.

p408e-2 (held-out 455 -> 461, commands.tsv and recall unchanged; the six new asks are held-out rows labelled allow, each `VAR=x bash scripts/...` with an assignment REQUIRE_GITLEAKS, VULN_SCAN_IMAGE_DIGEST, EVIDENCE_RUN_ID, N, CI_MUTATION_SHARD_PIPE_DEFAULT or SOAK_MINUTES in front of an interpreter): (1) any `--` word with a letter after it that is a prefix of an exec-class long option asks (`--u=x`, `--e=x`). (2) a `git config` read is exempt only as exactly `git config [--global|--local|--system] (--get|--get-all|--get-regexp|--list|-l|get|list) [KEY]`; a read flag after a positional is a positional (git stops reading options there). (3) on a line that pipes or redirects into ssh, the remote command (found after the options that may follow the host) must be one of ls cat echo true uname hostname id whoami, else ask; an option it cannot read asks. (4) an assignment in front of an editor, pager, man, vim family or interpreter asks unless its name is LANG, LC_*, TZ, TERM, COLUMNS, LINES, NO_COLOR, CLICOLOR, CLICOLOR_FORCE or an inert GIT_* name; in front of git only HOME, XDG_CONFIG_HOME, PATH, BROWSER, SHELL, MANPATH, MANOPT, LESSKEY ask (commands.tsv on master allows `env FOO=1 git push origin feature`); LD_PRELOAD, LD_LIBRARY_PATH, DYLD_*, BASH_ENV, ENV, PROMPT_COMMAND, PYTHONSTARTUP, PERL5OPT, NODE_OPTIONS and RUBYOPT ask in front of any command. (5) program names are case folded and lose .exe/.com/.bat/.cmd before the crontab and scheduler lookups; launchctl is allowed only with a literal list, print, print-cache, print-disabled, blame, version or help, schtasks only `/query`, at only `-l`, batch and systemd-run never.

p408f (held-out 461 -> 462, commands.tsv and recall unchanged; the one new ask is a held-out row labelled allow, the bare assignment `IFS=$' \t\n'`): `ssh host CMD` on a stdin-fed line is read-only only when the remote string is exactly ONE literal program word that EQUALS an allowlist entry (`ls cat echo true uname hostname id whoami`: not a path, not a basename) followed by literal words without `; | & < > $ ` ( ) * ? [ ]`, a backslash or a newline; without stdin, a remote string with `$(`, a backtick, a variable word or a newline asks. Environment names that make any program load code ask in front of any command by FAMILY (`LD_*`, `DYLD_*`, `PYTHON*`, `PERL5*`, `RUBY*`, `NODE_*`) and by name (`PERLLIB`, `JAVA_TOOL_OPTIONS`, `_JAVA_OPTIONS`, `JDK_JAVA_OPTIONS`, `BASH_ENV`, `ENV`, `BASHOPTS`, `SHELLOPTS`, `PS4`, `PROMPT_COMMAND`, `GCONV_PATH`, `IFS`); the only exceptions are the EXACT names `PYTHONUNBUFFERED`, `PYTHONDONTWRITEBYTECODE`, `NODE_ENV` (plain switches that load nothing, common in repo scripts) and an EMPTY `IFS=` (switches word splitting off; eight held-out `while IFS= read -r` rows would otherwise have started asking).

p408g (corpora and verdict digests unchanged: no corpus row moves): the non-stdin `ssh host CMD` check read the raw words for `$(`, a backtick and a newline only, so an ANSI-C `$'..'` word that does not start the word (`ssh host echo a$'\x3b'rm`: the tokenizer does not decode `$'..'`, the remote shell does) or a backslash (`ssh host echo 'a\;rm'`) hid a second remote command. Any ANSI-C word or backslash after the ssh host now asks, with or without stdin. The other raw `$(` / backtick checks (the interpreter-text loops) were probed with `$'..'` words and already ask through the option / program-name expansion rules, so they are unchanged. Not widened: `ssh host 'df -h | head'` without stdin stays allowed (an existing p408f allow row), so `; | & < > ( ) * ? [ ]` ask only on the stdin path.

p408h (heldout asks 462 -> 461: `o+="${o:+ }$q"` is now an assignment word, not a program name built by an expansion, a false ask gone; commands and recall unchanged): (1) `NAME+=value` is an assignment word like `NAME=value` (bash and zsh export it): `BASH_ENV+=/tmp/e bash x`, `LD_PRELOAD+=x ls`, `GIT_PAGER+=x git log`, `EDITOR+=x vim f`, `env BASH_ENV+=x bash x` reached the guard as a program name and skipped the environment allowlist and loader prefixes. Every place that skips assignment words in front of a program uses the `+=` form; the literal-tracking sites (`x=/tmp/a; x+=/..`) still read `NAME=` only. (2) ssh / scp / sftp options that run a local program ask: `-o` with a key outside an inert allowlist (Port, User, BatchMode, StrictHostKeyChecking, ConnectTimeout, ServerAlive*, IdentityFile, IdentitiesOnly, LogLevel, Compression, ConnectionAttempts, UserKnownHostsFile, PasswordAuthentication, PubkeyAuthentication, TCPKeepAlive, AddressFamily), `-F`, scp / sftp `-S`, sftp `-D`, `-I`; rsync `-e` / `--rsh` anything but a plain `ssh` or `ssh -p N`, and `--rsync-path`. (3) `cmd`, `powershell`, `pwsh` ask always (a command language the guard does not read; decided, not judged like `sh -c`). (4) `base()` is the one head-name helper (basename, case folded, `.exe` / `.com` / `.bat` / `.cmd` stripped): `SUDO`, `ENV`, `Bash`, `ssh.exe` are the programs they name; a destructive-command head spelled `RM` / `Git.EXE` is judged a second time folded (the scheduler and crontab names already fold themselves).

p408i (review of p408h; heldout asks 461, commands and recall unchanged, no digest moves): (1) scp `-D` (a local sftp-server program) asks like sftp's. (2) ssh / scp / sftp / rsync command lines are parsed word by word to the end, only `--` stops: a short option letter outside the tool's table of known flags and valued options asks (`ssh -P tag` is known, `-Z` is not), `-o` with a key outside the inert allowlist, `-F`, `-I`, scp / sftp `-S` and `-D` ask after the host, after the paths and inside a remote command alike. Cost, decided blunt: `ssh host grep -o foo f` and `ssh host ls -h` ask, the remote command's own options are read as ssh's; `ssh host ls -la`, `ssh host -T ls`, `ssh -p 22 host ls` stay allowed. (3) `wsl` / `wsl.exe` is a wrapper that runs its argv: `wsl [-d D] [-u U] [--cd P] [--system] [-e|--exec|--] CMD` judges CMD as if run here (without `-e` the words are joined and read by the distribution's shell); `wsl -l -v`, `--status`, `--version` pass, any other option (`--unregister`, `--shutdown`, `--export` ...), a non-literal word and no command at all (an interactive shell reading stdin) ask. `bash.exe` is the shell `bash`; `wslpath` is a different program and unaffected.

p408j (closes the p408i gap, no digest moves): `sftp -b ANY` (a file, `-` for stdin, a non-literal word, also glued `-bFILE` or inside a cluster like `-qb`) asks: the batch's `!cmd` lines run locally and the file or stdin is not read by the guard. Option audit of ssh / scp / sftp for anything else that reads commands from a file or runs a local program: `-F` (config: ProxyCommand), `-o` (allowlist; `Include`, `LocalCommand`, `ProxyCommand`, `KnownHostsCommand` outside it), `-I`, `-S`, `-D` already ask; `-E` (log file), `-i` / IdentityFile, `-J`, `-s`, `-X`, `-O`, `-Q`, `-c`, `-B`, `-R`, `-l`, `-P` read no commands. `sftp host` (interactive, no batch) stays allowed: it reads commands from the terminal, not a file. Also (review of 2ab72f77): three ssh option parsers disagreed (`_REMOTE_VALUED` knew `-P`, `_SSH_VALUED` did not, `analyze()` had its own tuple), so `ssh -P x host 'rm -rf /etc/x'` took `x` for the host and the remote command was never judged. One walker, `_ssh_host_index`, built from `_REMOTE_VALUED` / `_REMOTE_FLAGS` (bundled flags, attached values, `-vp 22`), is used by the indirect-execution check and by `analyze()`; `_SSH_VALUED` is derived from the same table; an option outside the table asks (`unparsed-ssh`).
