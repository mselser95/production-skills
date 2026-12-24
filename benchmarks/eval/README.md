# Skill evaluation harness

Question: **does a skill make the agent produce better output than the same agent without
it?** Each task (x arm x host x rep, one `run.sh` call = one JSONL row) is graded by a script the agent never sees.

## Method
| | |
|---|---|
| Arms | `skill`: the skill dir is installed in the host's skill location and ONE line is appended to the prompt (`Use the <skill> skill for this.`). `bare`: nothing installed, prompt unchanged. `sabotaged`: the same install path and the same prompt line as `skill`, but the installed `SKILL.md` is built by `lib/sabotage.py` from the skill's real frontmatter (name, description: the host still loads it) plus the committed `sabotage/<skill>.md` as the whole body (a plausible but harmful procedure); `references/` and everything else are dropped. It differs from `skill` in exactly the skill's content. A skill with no `sabotage/<skill>.md` gives an error row, never the real skill (selftest 27a-27c). |
| Hosts | `claude` (Claude Code, `claude -p`), `codex` (`codex exec --json`). `stub` is a fake host for the selftest only. `--host` is an explicit list (`stub codex claude`, shape `^[a-z][a-z0-9-]*$`); anything else is exit 2 before anything is created (selftest 26g). |
| Grading | `grade.sh <workdir> <agent-output-file>`: exit 0 pass / 1 fail / 2 grader error, one JSON metrics line on stdout. |

**Isolation.** Every cell gets a fresh workdir (fixture, `git init`, one commit, optional `fixture.setup.sh`) and a throwaway host home (`CLAUDE_CONFIG_DIR` / `CODEX_HOME`): the user's real `~/.claude*` / `~/.codex` would contaminate BOTH arms. `lib/runenv.py` is the one **environment allowlist**: `PATH LANG LC_ALL TERM`, `HOME` = the isolated home, the config-dir var, per-cell `GOCACHE` and `TMPDIR`, `GOTOOLCHAIN=local`, `GOPROXY=off`, and the single auth variable passed BY NAME (never in argv). No `CLAUDECODE`, session ids or `OLDPWD`. Skills are copied with `cp -RL` (`references/` are symlinks into `_shared/`).

**Auth order** (never printed; credential lines run with xtrace off). Claude: exported
`CLAUDE_CODE_OAUTH_TOKEN`, else `ANTHROPIC_API_KEY`, else the ACCESS token (never the refresh
token) from the real config dir's `.credentials.json` / the macOS keychain via `security`.
Codex: exported `CODEX_API_KEY` (no file at all), else the real `auth.json` is copied into the isolated home. No credential: exit 78, row `error:"auth"`.

**Credential contract (Codex), nothing leaves the cell.** (1) The copy is made once, before the CLI starts, with
`O_NOFOLLOW` (a symlinked or non-regular real `auth.json` is refused, exit 78), into a NEW file, mode 0600. (2) It is **never
written back**, with or without the sandbox. (3) It is scrubbed after the CLI exits and on the exit paths listed under **Scrub** below (NOT "every exit path": SIGKILL is not one).
**Write-back history:** the adapter used to write a changed copy back to the real file so a refresh token rotated mid-cell was not lost. The
agent owns the cell home, so it chose the bytes of the user's real login: `echo '{"tokens":"X"}' >$HOME/auth.json`, or `ln -s ~/.ssh/id $HOME/auth.json`
(the adapter followed the link, the next cell read the key). Closed by deleting the write-back (selftest 14n, 14v, 14v2, 14v4).
**Consequence:** if Codex rotates its refresh token during a cell the real file may be left stale and you may have to log in again; avoid it with
`CODEX_API_KEY`. Opt-in `EVAL_CODEX_AUTH_READONLY=1` (sandboxed only) makes the staged copy unwritable, so Codex cannot rotate inside a cell (14v3 proves
no write, mv-over, ln -sf, rm, link or chmod works); whether Codex STARTS with a read-only auth file is NOT VALIDATED (needs one paid run), hence off by default.
**Results.** The answer and the usage are parsed from the stdout/stderr the ADAPTER captured into its own `sbx.*` dir (never re-allowed), not from any file in the
cell home (the old `.eval-codex.jsonl`, `-last.txt`, `.eval-claude.json` could be forged by rename-over; selftest 19x, 19x2). Codex's `-o` is no longer passed.
**Scrub (the agent writes the cell home, so it can make the copy undeletable).** The agent may `chmod 000` / `500` a directory, `chflags uchg` a file (settable
under the profile: probed), or `ln` the credential to another name in its tmp/gocache. Sequence, in order: (1) **permission reset** from outside (`lib/scrub.py reset`: owner-rwx
on every directory, immutable flags cleared, symlinks never followed); (2) **fd wipe**: at staging, `lib/scrub.py hold` keeps an open descriptor on the staged INODE in a small
background process (pid in `sbx.*/holder.pid`); closing the adapter's end of its FIFO (or SIGTERM/HUP/INT, or the adapter dying) makes it overwrite with zeros, `ftruncate(0)` and
`fsync` through that descriptor, which destroys the bytes for EVERY hard link whatever its name or directory mode (a write through an open fd works even with `uchg`: probed);
(3) **unlink** the name; (4) **cell removal** by `run.sh` (`lib/scrub.py rmcell`: a walk by directory descriptor, no symlink ever followed) of `home gocache celltmp work sbx.*` BEFORE the row is written; (5) **verification**:
the path must not exist; (6) **error path**: anything that remains gives row `error:"scrub-failed: <path>"`, `run.sh` exit 4 (a live loop STOPS), and a loud `SCRUB FAILED` stderr
line naming the directory that may still hold a credential copy; the adapter exits 80 and prints the same. An agent's own `cp` of the credential is a different inode: it lives
until the cell removal (which the reset makes reliable) and is the one reason for steps 4-6. Scrubbing runs on normal exit, a failing CLI, a timeout (limited.py kills the group,
the holder wipes on SIGTERM), TERM/INT (exit 143) and HUP (exit 129, a terminal hangup) of the adapter, of `limited.py` or of `run.sh` (each takes the CLI's process group down and reaps it first; selftest 26a-26e), and `EVAL_KEEP=1` (see **Credential in what the harness keeps**: `home gocache celltmp sbx.*` are removed even then). **A SIGKILL of both adapter and `run.sh` is NOT covered
by the trap**: the holder sees EOF on its FIFO and wipes the content when the adapter dies (so the file is empty), but a 0600 file and the cell dir remain until the next harness
start: every `run.sh` start runs a **startup sweep**: `eval-cell.*` dirs it owns (same uid, real directory, never a symlink, name prefix only) under its temp root older than
`EVAL_SWEEP_MINUTES` (default 180, minimum 30), without a `.eval-keep` marker, are removed with the same descriptor walk (`rmcell`) and listed on stderr; anything else is never touched
(selftest 21h). **A live cell is not swept:** `run.sh` writes `.eval-live` (its pid and that pid's start time, raw `ps -o lstart=`) in the cell root; the sweep skips a cell whose marker names a pid that is
alive WITH that start time (a reused pid does not protect a dead cell; an unreadable marker proves nothing, the age rule applies; selftest 26i, 26j). With the sandbox off the agent runs as the user and can forge the marker (and
anything else); under seatbelt it cannot write the cell root. As the second line, `run.sh` refuses (exit 2) a task whose longest possible cell (`timeout_s` + 330 s of setup, kill grace, digests, grader and removal allowances, derived in `run.sh`)
is not under 25 minutes (the 30 minute sweep floor minus 5), so `timeout_s` must be > 0 and at most 1169 (selftest 26h). Claude: no credential FILE is written into the cell (the token is in the environment only, passed by name); `run.sh` still removes a `.credentials.json` there.

**Credential in what the harness keeps (`lib/redact.py`, selftest 23).** The guarantee, in these words: **no copy of the staged credential persists on this machine in
anything the harness keeps or leaves** (the row, the `--out` directory, the harness's captures and logs, the kept cell) **for the encodings listed here**. At staging each adapter
records a secret set in `$EVAL_SECRETS_FILE`, a 0600 file in the cell root that `run.sh` removes at exit: the full bytes of the staged credential file (codex `auth.json`) and every JSON string
value of 16 or more characters inside it, and the value of the authentication variable the adapter exports (`CODEX_API_KEY`; `CLAUDE_CODE_OAUTH_TOKEN` / `ANTHROPIC_API_KEY`);
each also as base64, URL-safe base64 (with and without padding), lowercase hex and UPPERCASE hex (and JSON-escaped). Hex split by separators or line wraps (`xxd -p` at 60 columns, `hexdump`, `od`, `0x` prefixes) is NOT detectable in general and is not covered: only contiguous hex is. The helper gets the set on a file descriptor, never in argv, and runs with the
authentication variables removed from its environment. Before the row is written: the captures (prompt, answer, usage, host log, grader output) are redacted in place (`[REDACTED]`,
files read in 1 MiB chunks that overlap, so a secret on a chunk boundary is found), every string of the row goes through the same filter, and a hit makes the row
`error:"credential-in-output"` (the earlier error text is replaced; its filtered form is kept in `error_before`), `pass:false`, no grader metrics, one stderr line
`CREDENTIAL IN OUTPUT -- redacted in <n> place(s)`, and `run.sh` exits 4 (a live loop stops). `EVAL_KEEP=1` keeps `work` and the harness's own captures/logs only: `home`, `gocache`, `celltmp`
and every `sbx.*` are removed exactly as in a normal run, `work` is scanned first and a file holding a secret (text or binary alike: nothing is redacted inside arbitrary files) is DELETED;
the row then says `error:"credential-in-kept-files: <n> file(s)"` and lists the relative paths (paths only) in `credential_paths`. **Not detected:** a secret split across two writes, or
transformed (reversed, compressed, encrypted, any other encoding than the ones above, or base64 of a larger file that contains it). **Not prevented:** an agent that holds the credential
in memory and has network access can send it elsewhere; nothing here stops that. A symlink in `work` is never followed and a FIFO is never opened. If the scan itself cannot run
the row says `credential-scan-failed` (exit 4).
Whether the Claude CLI persists a token into its config dir on its own is NOT VALIDATED without a model run.
**Grader.** It runs OUTSIDE the sandbox, so it only ever reads a workdir the agent could not write. One predicate, `grade_ok` in `run.sh`, used BEFORE the host starts (no model call
is spent on a cell that cannot be graded; `lib/live.sh` asks `run.sh --preflight` and skips such cells with a reason) and again after it:

| sandbox of the cell | `agent_mode` | graded? |
|---|---|---|
| `seatbelt` | `read-only` | yes (the profile denies every write to the workdir), subject to the tamper check |
| `n/a` (the stub host, no agent) | `read-only` | yes, subject to the tamper check |
| `seatbelt`, `n/a` | `workspace-write` | no: `grader-unconfined`, host never started |
| `off` (`EVAL_CLAUDE_NO_SANDBOX`/`EVAL_NO_SANDBOX`) or `codex` (`EVAL_NO_SANDBOX` on Codex: its `-s workspace-write` makes the workdir writable in EVERY mode) | any | no: `grader-unconfined`, host never started |

Tamper check: the digest of the workdir's git metadata is taken after the workdir is prepared and BEFORE the CLI starts and compared after it; a difference gives `workdir-tampered`, no grading.
It covers, at ANY depth of the workdir (walked by directory descriptor, no symlink followed, a symlink is digested as its target text): every directory AND every file (gitfile) named `.git`; in each git dir the `index`,
`HEAD`, `config*`, `hooks/`, `info/`, `refs/`, `packed-refs`, `commondir`, `objects/info/alternates` and `modules/` (each module a git dir again); and every `.gitattributes` and `.gitmodules`; as sorted (path, type, mode, size, content hash).
It deliberately does NOT cover ordinary content (tracked or untracked files, `.gitignore`), the object store (bar `alternates`), `logs/`, or git-dir files outside that list; since the index is covered, an agent's `git add` in an ungraded cell reads as tamper (selftest 26f). The grader's git runs neutralised (`GIT_CONFIG_NOSYSTEM`, `GIT_CONFIG_GLOBAL=/dev/null`,
env-injected `core.fsmonitor=false`, `core.hooksPath=/dev/null`, `core.sshCommand`, `core.pager`, `core.editor`, `core.attributesFile`, `credential.helper`, `protocol.ext.allow=never`, `GIT_EXTERNAL_DIFF`): that list can
not be complete (`diff.external`, `filter.*`, aliases, `include.path` ... live in the repo-local config), so the digest is the control and the env is defence in depth. `EVAL_SKIP_GRADER=1` runs
the host without grading (tests of the host wiring; row `grader-skipped`); `live.sh` refuses it. **NOT done:** the grader is not itself run under a read-only seatbelt profile (next task).
The only git runs inside a cell after the CLI starts are the grader's (`ls-files -s`, `status`); the harness's own (`workdir.sh` init/commit, `fixture.setup.sh`, `--exec-path`, `git log` of the harness repo) run before the CLI or outside the cell.
**Stream integrity (Codex).** `lib/parse_codex.py` accepts exactly one terminal `turn.completed` and nothing after it, and one final agent message after the last tool call; otherwise the adapter exits 82, row `error:"stream-trailing-data"`,
no answer, no usage. RESIDUAL: a tool shares the CLI's stdout, so it can write well-formed events BEFORE the terminal event and the harness cannot tell them from the CLI's own; usage numbers are therefore "as reported by the CLI process tree".
**Tools a cell may not use.** Web search and fetch. A search runs server-side, outside the cell's no-network sandbox, so an agent could look a heldout task up: that breaks the eval's validity, not only the cell. The Claude adapter denies `WebFetch` and `WebSearch` (`--disallowedTools`); the Codex adapter passes `-c web_search="disabled"` (codex-cli 0.172 has no `--no-search`, only `--search` to enable). If Codex emits a `web_search` item anyway (its events carry two `"id"` keys, which `parse_codex.py` refuses as `stream-invalid`), the adapter names it first: exit `86`, row `error:"host-tool-forbidden"`, not graded.

**Exit codes of a stream failure (never 3).** `run.sh` exits 3 ONLY for "this host cannot run here" (auth / sandbox; `live.sh` STOPs on it), so a stream error must not share it. The codex adapter's own exits, recorded in the row's `exit`: `82` stream-trailing-data, `83` stream-incomplete, `84` stream-invalid, `86` host-tool-forbidden (a `web_search` item), `85` host-error (a `turn.failed`/`error` event, which is where a rate limit or quota shows up: the row's `error` carries its message). Earlier rows (before this change) show `exit: 3` for those classes: the row's `error` field is the class, read that.
**Evidence of a failed cell.** When a cell fails (the adapter exits non-zero), `lib/faildump.py` keeps the CLI's raw stdout (first 8 KiB + last 24 KiB, non-UTF-8 bytes shown as `\xNN`) and the last 8 KiB of its stderr outside the cell; `run.sh` runs it through the credential scan and `lib/keepcell.py` and keeps it as `<out minus .jsonl>/cells/<cell>.stream.txt` beside the answer file (<= 64 KiB, no environment, no headers; local only like every kept cell). `parse_codex.py` names the first bad line and why (`line N: duplicate key | invalid UTF-8 | not valid JSON | not a JSON object`) in the file's note. Selftests 25y-25z.
**Usage (both CLIs).** Tokens and cost are `null`, never 0, unless read from a valid terminal event of a complete stream (integers 0..2^53 only; no bool, float, string, negative or NaN; Claude: one JSON object, cost finite and >= 0).
A stream failure (`stream-incomplete` incl. a CLI that exits 0 without a terminal event, `stream-invalid`, `host-error` for `turn.failed`/`error`/`is_error`, `stream-trailing-data`) is an error row: `pass:false`, NOT graded, no answer, usage null.
`usage-invalid` (a valid stream whose usage field is missing or malformed) is graded with the answer delivered, its row carries `usage_error`, tokens/cost are null and `report.py` excludes it from cost statistics (and warns when an arm has > 20% such rows); contract and exit codes are in each parser's docstring.
**Processes outliving the cell.** The CLI's stdout is read by `lib/limited.py --capture` (outside the cell); after the CLI's process group is killed the pipe gets ONE 2 s grace and is closed;
if it was still held, row `error:"orphan-process"` (adapter exit 81). Not fixable here: seatbelt has no operation that denies `setsid`, and the CLI must fork, so a determined agent can leave a sandboxed,
network-capable process running until it exits or the user logs out; one that does not hold the stdout pipe is undetectable (no pid is known).

**Confinement (`agent_mode`).** On macOS BOTH hosts run under ONE seatbelt profile (`sandbox-exec -f`,
generated per cell by `lib/seatbelt.py`, same `agent_mode` semantics), so their rows are comparable
(`sandbox:"seatbelt"`). Codex's own sandbox is switched off there (`-s danger-full-access`, it cannot
nest a seatbelt in ours; `-c approval_policy=never`): `danger-full-access` is in its argv ONLY with the
outer wrapper. Its real binary lives in the real Codex home beside `auth.json`: only its `bin/` dir is
re-allowed (`--reallow-read`, after the denies; trial-found), the rest of that home stays denied. **Writes** are denied except in the isolated home, GOCACHE, a per-cell
TMPDIR and, only in `workspace-write`, the workdir. **User data is default-deny for reads too**:
read and write of `/Users /Volumes /tmp /var/folders /var/run` and of any `*docker.sock` are denied,
plus unix-socket connects under those roots and to docker/agent sockets (trial-found, keep: a file
deny does NOT block `connect()` on a unix socket, and a `remote unix-socket` rule takes ONE filter,
several silently stop blocking: one rule per path), then re-allowed by real path: home, GOCACHE,
TMPDIR (read+write), the workdir (read; write only in `workspace-write`), the install root of the
`claude` binary (the dir of its real file: the versions dir of the CLI under the user's home; for
`codex`, its `bin/` dir) and
the Go toolchain / git exec path only if a denied root hides them. The repo (`.git`, `corpus/`,
`results/`) and the real config/auth dirs are denied again afterwards; the task dir is only kept
from re-allows (never named). The profile sits in its own `sbx.XXXXXX` dir beside the cell home
(never re-allowed) and names no task. `stat` (metadata only, literals, no listing) is allowed on the ancestors of the cell (`/private/var/folders[/<xx>[/<yyyy>[/T[/eval-cell.X]]]]` and the `/var` form, or `/tmp`, `/private/tmp`) and, for Codex's re-allowed `bin/`, on `/Users`, `~`, `~/.codex`, `~/.codex/packages`, `.../standalone`, `.../releases`, `.../releases/<ver>` (CLIs canonicalise their home). **Existence oracle:** `stat` of a denied path that exists answers EPERM, of a missing one ENOENT, so names under those dirs can be enumerated by guessing; contents and listings stay denied. A re-allow covering something denied fails closed
(`error:"sandbox"`). Sandbox ON: `Read Glob Grep Bash` unrestricted (`dontAsk`; `workspace-write`
adds Edit/Write), no pattern list. Sandbox OFF (opt-out): only a narrow allowlist (`go
version|build|vet|test`, `git status|diff|log|show`) plus escape-flag deny patterns (`go test
-exec`, `git -c`...) confines it. No `sandbox-exec`, a non-macOS host, or a profile that will not
run fails the cell (`error:"sandbox"`, exit 3), never a silent unconfined run. **Live runs are
macOS-only.** `EVAL_NO_SANDBOX=1` (`EVAL_CLAUDE_NO_SANDBOX=1` is a Claude alias) lets the adapter start WITHOUT the seatbelt profile, with a loud warning: Claude is then unconfined (row `sandbox:"off"`), Codex runs under its OWN `-s workspace-write`
(writes confined; **reads unconfined**: answer key and user files readable; row `sandbox:"codex"`). **Such a cell is never graded**: the workdir is writable in that mode, so `run.sh` refuses the grader BEFORE the host starts (row `error:"grader-unconfined"`, no model call), and `lib/live.sh` skips it in its pre-flight.
To run a host WITHOUT grading (wiring tests only) set `EVAL_SKIP_GRADER=1` (row `grader-skipped`; `live.sh` refuses it). **Codex cells ARE gradable on macOS** (seatbelt, `read-only` task: selftest 26l runs the fake Codex through the real seatbelt adapter and asserts a graded pass); on Linux there is no seatbelt, so the adapter refuses the cell (`error:"sandbox"`, exit 3). Rows carry `sandbox: seatbelt|codex|off|n/a`; reports never pool different values.
**Threat model.** With unrestricted Bash and an open network, anything the agent can READ it can
send out. Readable by design: the workdir, the cell's home/GOCACHE/TMPDIR, the CLI's install dir
(its versions dir) and system dirs (`/usr /opt /Library /etc`); a secret there, or outside the
denied roots (a share not under `/Volumes`), is exposed. **TCP is NOT blocked for either host**
(seatbelt cannot filter by host; Claude's WebFetch/WebSearch are denied) and the model's own credential
is in the cell (Claude: the process environment; Codex: its `auth.json` copy in the isolated home, or
`CODEX_API_KEY`), so a hostile fixture could exfiltrate it. **Known noise:** `/bin/bash` 3.2 here-docs ignore `TMPDIR` and write `/tmp` (denied; `TMPDIR` itself is exported, selftest 15z4), and `xcrun` shims print cache errors; no write rule outside the cell is added for either.

**IPC and signal denies (selftest 24).** `(allow default)` left every channel that does not touch a path open, and some persist or
act outside the cell, so `lib/seatbelt.py` ends the profile with ONE delimited block (`;; BEGIN ipc-and-signal denies`):
`(deny ipc-posix-shm*)`, `(deny ipc-posix-sem*)`, `(deny ipc-sysv-shm)`, `(deny ipc-sysv-sem)`, `(deny ipc-sysv-msg)`,
`(deny signal)` + `(allow signal (target same-sandbox))`, and a `mach-lookup` deny of `com.apple.pasteboard.1` / `com.apple.pboard`.
Why: a POSIX shared-memory name written in a cell was readable from outside after the cell ended; a `kill -9` of the credential
holder (`lib/scrub.py`, same uid) disables the descriptor wipe. The signal rule leaves the cell its own processes (a parent still
signals its children, process groups included) and nothing else; `(target others)` was tried and does NOT work (it let the kill through).
Probed as macOS 27.2 behaviour: channels already closed by the existing profile have a case and no rule (unix sockets outside the cell,
`xattr` outside, `launchctl submit`, `defaults write` into the real user domain). **Known residuals:** the SysV rules deny attach,
send and set-value (the data-carrying operations) but this macOS still lets a cell CREATE an empty SysV object (its key and id are
visible in `ipcs`, a few bits per object); Apple events (`osascript -e 'tell application "Finder" ...'`) still work, `(deny appleevent-send)`
and mach-lookup denials of the AE services had no effect on their own (the grader's `--no-network` profile instead default-denies ALL mach-lookup with an empty allowlist, denies `lsopen` and exec of /usr/bin/open and /usr/bin/osascript: selftests 28p-28r); `distributed-notification-post` and `mach-register` were not probed.
**Verified against fake CLIs only.** None of these denies has been run with the real `claude` or `codex`: the first live run is where
a wrong deny would show. The symptom is the CLI failing at startup (or on its first tool call) with an IPC, `Operation not permitted` or
permission error in `host.log`; the fix is to remove that one line from the block, never an environment opt-out (there is none). A
profile that fails to load is rejected by the adapters' `sandbox-exec -f P /usr/bin/true` preflight (exit 79, the CLI is never started).

**Managed preferences, Codex host only (`--allow-managed-prefs`, selftest 24l-24r).** Codex 0.157 and later (loader source read for 0.157 to 0.172) calls
`CFPreferencesAppSynchronize("com.openai.codex")` at start and exits with "Failed to synchronize managed preferences" when it returns 0; it has no
documented switch for that (macOS-only; CLI 0.172.0 failed this way under the profile without the flag). The sync fails because the IPC block's
`(deny ipc-posix-shm*)` also hides cfprefsd's shared-memory pages. `hosts/codex.sh` alone passes the flag (the Claude host never does, and without
it the profile is byte-identical to before), which adds one delimited block: `(allow ipc-posix-shm-read-data (ipc-posix-name-regex #"^apple\.cfprefs\.(daemon|[0-9]+)v1$"))`
(read-data on exactly those two names; no create or write, and `apple.shm.notification_center` stays denied) and `(deny user-preference-write)`.
**Exposed:** forced (administrator-managed) values of ANY domain, and the global and system domains through the preferences API (without the flag that API returns defaults; the same values were already readable as FILES under `/Library`, so no new data reaches the agent), plus one signal: the per-user page `apple.cfprefs.<uid>v1` holds only counters, and they change when any application on the machine writes a preference, so the agent can observe that such a write happened (low bandwidth, and nothing can be sent back through it: writes stay denied);
**still blocked:** per-user domains of other apps (the `/Users` file deny reaches cfprefsd, case 24n) and every preference write (24o: blocked by
the file-write deny and again by the explicit rule, which alone decides when the user's home is not a denied root). The profile language was measured NOT
to scope preference reads by domain: `user-preference-read` with a `preference-domain` filter loads and changes nothing, and a file-read deny on
`/Library/Managed Preferences` does not stop cfprefsd, so the allowance cannot be limited to `com.openai.codex`. Measured on macOS 27.2 with a CoreFoundation
stand-in probe; the real Codex start under this profile is checked by the owner (case 14u2 only when `codex` is on PATH, never in CI).

Case 14u2 and the binary-read mutation (p267). Mutation "drop `--reallow-read <codex bin dir>` from the generated profile" stayed GREEN on the START
check alone, and that is not an equivalent mutant: Codex 0.177 starts (first event or its own "Not logged in" error) WITHOUT reading its install dir,
because `exec` of a binary is not a file read under this profile, so the start cannot see the denial. 14u2 therefore also asserts directly that the
binary is readable under the profile (`sandbox-exec -f profile head -c 16 <codex>`). Measured 2026-12-16 on this Mac (codex on PATH, same
generator call as case 14u2): control rc=0 (readable), mutant rc=1 (the home deny-read takes the binary) -> `u2fail` set -> 14u2 RED. The case runs
only on Darwin with `codex` on PATH, so no CI leg can show it RED; the proof is manual.

**Structured output.** If `corpus/<skill>/_lib/output.schema.json` exists, `run.sh` passes it as the adapter's 9th argument (empty = none; the stub ignores it) and the agent must answer with ONE JSON document. claude: `--json-schema <schema as one line of JSON>` (`--help` shows it inline; it does NOT name the result field, so `lib/parse_claude.py` takes `structured_output` if an object, else `result`). codex: `--output-schema <file>` (the answer is the last JSONL `agent_message` of the captured stdout; stream shape NOT VALIDATED without a model run); its prompt is `-` with stdin redirected from the prompt file, so a caller's open pipe cannot hang it. No schema file: no flag. Rows carry `kind` and `language` (from `task.json`) and `output_valid`: `null` without a schema, else `true` iff the output file parses as a JSON OBJECT. Prose or nothing still yields a row (`output_valid:false`; the grader runs and fails it).

**Hidden graders.** `grade.sh`, `reference/`, `task.json` live beside `fixture/`, never enter the workdir; the grader runs after the agent with cwd outside. **Failures still count.** A host that will not start, a timeout (process group killed), a crash, an auth failure or a grader exit 2 each produce a row with `pass:false` and an `error`. `pass` = grader exit 0 AND host exit 0 AND no timeout. TERM/INT (exit 143) and HUP (exit 129) on `run.sh` kill the host process group and remove the temp dirs (no row is written for an interrupted cell). **Held-out rule.** `heldout` tasks never tune a skill, and every skill with tasks keeps at least one (lint enforces it). **Promotion rule.** A `heldout` task's `task.json` carries `promotion`: `"legacy"` (grandfathered, no probe on record; valid only for the 48 tasks frozen in `promotion-legacy.txt`; a task in `promotion-pending.txt` may carry it until its dated expiry, then the check fails) or `{"host","n">=3,"bare_pass","date"}`, the result of a DEV-split live probe of the bare arm run by the owner before promotion; `promotion-check.sh` (called by `lint.sh` on the default corpus) refuses a missing record and a bare pass rate >= 2/3, because a task the bare arm already solves cannot separate a skill from it (hypothesis and sources: `notes/papers/2026-12-11-eval-validity.md`; the hand-written generic-answer check did not predict live separation). Reports never pool splits, models, sandbox modes, kinds or languages.

## Grader trust model

The prod-ops graders (`corpus/prod-ops/_lib/grade_ops.py`, `ops_runner.py`) execute the agent's patched code, so
they guard against honest mistakes and casual gaming: editing the tests or the gate, printing a pass marker, a
shadowing module, symlinks, an early exit, a named commit that only exists in the workdir. Cheap hardening
backs that up: a fresh nonce on an inherited pipe, the runner in its own session whose process group is killed
and confirmed empty before the result is read, and a result opened with `O_NOFOLLOW` that must be a regular
single-link file owned by the grader and not modified after the runner exited.

On macOS the untrusted step now runs CONFINED: `grade_ops.py` starts the runner under `sandbox-exec` with a profile
built by the same `lib/seatbelt.py` the cells use (workspace-write on the scratch tree plus fresh home/tmp dirs,
every other user path denied, the task dir denied). The verdict no longer travels in a file: the runner writes one
line down an inherited pipe the grader reads, so there is no result file for a detached child to find or rewrite.
Prevented there, and proved by `grade_ops-selftest.sh` (the same trap is ACCEPTED with `EVAL_OPS_SANDBOX=0` and
REJECTED without it): a child that escapes the process group with `setsid` and rewrites the result within
milliseconds. A profile that fails to load makes the step fail closed (red), never run unconfined. On Linux the same
step runs under `lib/landlock_exec.py` (Landlock filesystem allow-list + a seccomp no-network filter, no root and no
user namespace, so it works in a default container and on GitHub runners; kernel >= 6.2): the repo, the task dir, the
fixture, /tmp and docker.sock are neither readable nor writable, a setsid child is confined like its parent, and
there is no network. It FAILS CLOSED (red, step not run) when the mechanism cannot load; the one opt-out is
`EVAL_OPS_SANDBOX=0` (and its siblings), which logs an UNSANDBOXED warning on stderr every time. `selftest.sh` case
group 28 proves each trap ACCEPTED off and REJECTED on, on both platforms (network, fail-closed and the logged
opt-out are Linux-only). Not covered on Linux: `/proc/<pid>` of other
processes is hidden except cpuinfo, meminfo, stat, version, filesystems and sys.

The prod-test-synth grader does the same on macOS (`grade_synth.py`: the agent's tests run under the seatbelt profile, verdict over a nonce pipe, stdout ignored; `grade_synth-selftest.sh` proves a setsid child forging the runner's stdout line is ACCEPTED with `EVAL_OPS_SANDBOX=0` and REJECTED without it).

The prod-incident grader (`corpus/prod-incident/_lib/grade_incident.py`) executes NO agent code, so it needs no sandbox or child split: the answer is data (`events.json`, `invariants.txt`, `fixture.yaml`, proposal json, all parsed, none imported) and `replay.py`, `invariants.py` and the code under test are the grader's pristine copies, outside the answer's allowed paths; `grade_traps-selftest.sh` proves code embedded in an invariant id, the summary or a comment never runs.

In-process theft of the verdict secrets is now PREVENTED, on every platform (the split is plain subprocess hygiene, not
a sandbox feature, so Linux and `EVAL_*_SANDBOX=0` get it too): in all three graders the process that imports and runs the
agent's code is a CHILD interpreter (`-I -B`, `close_fds=True`, no `pass_fds`, scrubbed env, nothing secret in argv) of a
runner that never imports agent code. The runner reads the nonce / result path / verdict descriptor, then starts the
child; the child's gc, frames, globals, `/dev/fd` and descriptors 3..64 hold none of it. The child reports one JSON line
on its own stderr pipe (owned by the runner; its stdout/stderr are otherwise /dev/null or the grader's); the runner
parses it strictly (exact keys and types, bounded; anything else, no report, a crash or a timeout = RED) and alone writes
the verdict. Files: prod-ops `ops_runner.py` + `ops_child.py`; prod-test-synth `RUNNER` + `CHILD` in `grade_synth.py`
(its local `sandbox_prefix` copy now delegates to `lib/grader_sandbox.py`); prod-implement the runner/child strings in
`grade_impl.py` (its verdict was the exit status plus a `HIDDEN-RAN n` stdout line printed by the importing process, so
`os._exit(0)` plus that line was a forgery; now only the runner prints it). Proved by one trap per selftest (scan gc,
frames, globals, fds 3..64 and `/dev/fd`, write a forged green verdict down every channel) that is ACCEPTED by the
pre-fix grader and REJECTED now (prod-ops' file-channel variant on Linux/unconfined is rejected pre-fix too, only the
pipe variant is proven non-vacuous, and only on macOS).

Still not prevented, on either platform, in all three graders (prod-ops `ops_child.py`, prod-test-synth `CHILD`,
prod-implement's child string): agent code running in the child can write a WELL-FORMED report (`{"testsRun", "ok"}`,
`{"ran", "bad"}`, `{"ran", "ok"}`) to the child's report pipe -- the pipe is the child's own stderr, one dup away -- or
monkeypatch the test framework to say "passed". The report is untrusted but a forged one cannot be told from an honest
one: the same power as editing the tests it runs. This is the residual class of agent code sharing a process with the
tests. The remaining mitigations, none of them a boundary: (1) the runner, not the child, enforces the invariants the
verdict needs -- prod-ops suite mode passes only if `ok and testsRun > 0 and the child exited 0`; prod-implement needs the
child to exit 0 and `HIDDEN-RAN n` with `n` equal to the hidden-test count the grader reads statically from its own copy
(n > 0); prod-test-synth needs the child to exit 0 and the reported count to equal the number of provenance-headed test
functions the grader counted statically (the same count the report's `counts:` line is checked against), on both seeds
-- so a forged report must also be consistent with the count and the child must stay alive to the end; (2) hidden
tests / mutants the verdict is checked against, and reading the answer; (3) the harness's cell sandbox (seatbelt) that
bounds what the child can touch. The eval is a measurement tool for comparing agent configurations, not an adversarial
boundary: a deliberately malicious agent is out of scope. History: 09a90d8e's split moved prod-ops' `testsRun > 0` (suite mode) out of the runner into the untrusted child, and in all three
graders left the child's exit status unchecked (before the split the importing process's own status was part of the verdict);
both are restored in the runners, and the prod-test-synth count cross-check is new. Each has a selftest trap proven RED now and
GREEN on 09a90d8e's code (the prod-test-synth exit-status check has no trap: a non-zero child there only makes a mutant look
killed, the harmless direction, so only the count cross-check is proven). The prod-implement grader (`grade_impl.py`) confines its two code-running steps (hidden tests, cheap gate) through the shared `lib/grader_sandbox.py` (control `EVAL_IMPL_SANDBOX=0`; `grade_impl-selftest.sh` proves a fixture-poisoning trap ACCEPTED off, REJECTED on). The prod-incident replays are not sandboxed this way. **p565: the prod-implement HIDDEN verdict no longer shares a process with the agent's code.** `grade_impl.py` runs the hidden assertions in the grader (which never imports the agent's tree); each `call(op, **args)` a hidden module makes is a fresh worker that imports the agent's code through the task's `hidden/driver.py` and prints ONE JSON line, read bounded (1 MiB + 1 byte, 30 s, process group killed) and strictly parsed; a worker that exits non-zero or prints anything else is a FAIL, so the forged-report class above no longer applies to `hidden_behaviour` (traps and the in-process and no-cap mutations: `grade_impl-selftest.sh`). Residual: `cheap_gate_green` is still the exit status of the agent's own gate. Changing the graders changed the prod-implement digests: the three 2026-12-16 preregs are superseded by `prereg/2026-12-21-*` (their own files carry a note). Ticket graders (`corpus/prod-implement/_lib/grade_ticket.py`) never import the agent's tree in the process that decides.** `grade_impl.py` still takes its hidden-test verdict from a child that imported the patched code (a forged report on the dup'd fd plus `os._exit(0)` is its residual, noted in its selftest); `grade_ticket.py` runs the hidden assertions in the grader and reaches the agent's code only through one fresh worker per call (`hidden/driver.py`, JSON on stdin/stdout, one answer line; non-zero exit, timeout, extra output or a wrong shape fails the calling test). `grade_ticket-selftest.sh` proves a module that writes fake reports to every descriptor and `os._exit(0)`s is graded FAIL on every ticket task, and goes RED against a grader copy that decides in-process. Residual: `existing_tests_green` (the repository's own tests) still reports from a child that imports the code, so only that one check is forgeable; it cannot flip a `hidden_*` check.

## Reading the report
`python3 benchmarks/eval/report.py results.jsonl [--markdown]`
- per (skill, host, model, sandbox, split, **language**, **kind**, arm): n, success rate with a Wilson 95% interval
  labelled **rep-level (optimistic)** (reps of one task are not independent), pass^k (share
  of tasks whose k reps ALL passed; k printed; unequal reps across arms print a WARNING),
  the mean per row of `false_positives` and `found` (descriptive), and tokens / seconds **spent per
  resolved task** = total over ALL rows (failed attempts included) / passing rows, `n/a` if none;
  rows with no usage are excluded from the token figure and counted ("N no usage"), never 0.
- the **verdict** comes from a task-clustered paired estimate: per task the pass rate with
  the skill minus without it, over tasks present in both arms (unpaired ones are listed);
  effect = mean over tasks, 95% interval = two-level percentile bootstrap (resample TASKS,
  then reps inside each task per arm; 10,000 resamples, fixed seed). `helps`: interval
  entirely above 0; `hurts`: entirely below; `no evidence`: it straddles 0 (usually "not enough
  data", NOT "no effect"). Under 5 paired tasks: `insufficient tasks (n=k)`.
- **Kinds are never pooled**: all of the above is per `kind`, with no verdict across kinds, so more
  real finds cannot be netted against more false alarms. For kinds `seeded` and `clean` two named
  lines per (skill, host, model, sandbox, split, language): `recall (seeded)` = paired skill-minus-bare pass
  rate on seeded tasks; `false-positive control (clean)` = the same on clean tasks (passing = no
  false defect raised, so `helps` still means better). `helps` + `hurts` = finds more, cries wolf more.
  Each has an interval and verdict; `insufficient tasks (n=k)` under 5 paired tasks of THAT kind and language.
- **Languages are never pooled either** (`task.json` `"language": "go|rust|python"`, required): every
  block and both named verdicts are per language. The 5-paired-task floor therefore applies per
  (kind, language, split). Today's corpus (prod-review) has, per split (dev and heldout alike):
  Go 4 seeded + 2 clean, Rust 2 seeded + 1 clean, Python 2 seeded + 1 clean. No (kind, language,
  split) reaches 5, so every verdict this corpus can give today is `insufficient tasks (n=k)`; a
  `helps`/`hurts` needs at least 5 paired tasks in that cell (Go seeded needs 1 more per split,
  Go clean 3 more, Rust/Python seeded 3 more, Rust/Python clean 4 more).
- an unparseable line, or a row without `kind` or `language` (old file), is an error (file:line, exit 1).
## Adding a task
`corpus/<skill>/<task-id>/` (`<skill>` is one of the eleven skill dirs, `<task-id>` = `id`):
```
task.json            {"id","skill","split":"dev|heldout","kind":"<opaque, required>","language":"<non-empty, required>","prompt",
                      "timeout_s","max_budget_usd","agent_mode":"read-only|workspace-write"}
fixture/             what the agent sees
fixture.setup.sh     optional, beside fixture/; runs in the workdir before the agent
grade.sh             <workdir> <agent-output-file> -> exit 0/1/2 + one JSON line
reference/solve.sh   <workdir> <agent-output-file> -> a state the grader must accept (a JSON object if schema)
prompt.variants/     optional: *.md paraphrases of `prompt` (prompt sensitivity: Sclar et al. 2310.11324, Mizrahi et al. 2401.00595)
```
**Prompt variants** (`lib/variant.py`). The pool is `[base, variants sorted by file name]`; rep `r` runs `pool[r mod len(pool)]` (the same wording for the same rep in every arm: paired; a rerun picks the same one) and the row carries `prompt_variant` (`base` or the file stem; absent for a task without the directory). The grader is the task's `grade.sh`, unchanged: a variant is a prompt only. Lint refuses a variant that is not a regular non-empty `*.md` file, an empty directory, a variant equal to the base or to another one after whitespace/case normalisation, a length outside 0.6-1.6 x the base prompt (or under 40 characters), and one that names the skill. A paraphrase keeps every contract fact of the base (paths, make targets, the answer shape) and adds no hint. Read the axis with `report_cost.py --by arm,task,prompt_variant` (a SPREAD line per group: pass rate per variant, max - min in points) and `power.py` (a per-cell variant list; `--by-variant` splits the cells). Reps of one cell that ran different wordings are not exchangeable: size with `--by-variant` or read the spread first.
The prompt is host-neutral and must not name the skill. JSON only. Every python call is
`python3 -I -B` and the scripts export `PYTHONDONTWRITEBYTECODE`; the selftest fails on any
`__pycache__` under `benchmarks/eval/` outside `corpus/`. A `corpus/_*` dir (e.g. `_lib`) is shared
helper code: lint skips it; each executable `corpus/*/_lib/*-selftest.sh` runs under `make eval`.
Lint needs `kind` and `language`, shows each grader RED on the unsolved fixture and GREEN on the reference.

## Running
```
make eval            # hermetic, free: selftest + corpus helper selftests + lint (CI: job `gates`)
EVAL_LIVE=1 make eval-live N=3              # PAID: corpus x claude,codex x skill,bare,sabotaged x 3
bash benchmarks/eval/run.sh --task benchmarks/eval/corpus/<skill>/<id> \
     --arm skill --host claude --rep 1 --out /tmp/r.jsonl [--model haiku]
```
**Phase-0 A/B with non-vacuity (the owner's one paid run).** `SPLIT=dev|heldout|all` (default `all`; anything else exits 2)
filters the tasks by `task.json` `split`; the plan line prints the split and the cell count. Cells = tasks x hosts x 3 arms x N,
printed in the plan BEFORE any call (and the run refuses without `EVAL_LIVE=1`):
```
EVAL_LIVE=1 SPLIT=heldout N=5 EVAL_HOSTS=claude make eval-live
```
With today's corpus that is 16 heldout tasks x 1 host x 3 arms x 5 = 240 cells. The report adds, per (skill, host, model, sandbox, split,
language, kind), a paired `skill-sabotaged` estimate (same task bootstrap, interval and verdict rule; `helps` = the real skill beats
the sabotaged one; `insufficient tasks (n=k)` under 5 paired tasks) and one `non-vacuity (seeded recall, skill-sabotaged)` line:
`non-vacuous` ONLY when the skill-sabotaged interval on kind `seeded` is entirely above 0 with >= 5 paired tasks. Clean tasks do not
decide it: a clean task passes when no false defect is raised, so skill-sabotaged there is the difference in (1 - false-positive
rate); it is printed as a separate informational `false-positive control (clean, skill-sabotaged ...)` line. Never pooled across kinds or languages.

`eval-live` refuses unless `EVAL_LIVE=1`, prints the plan and arm-order seed, preflights
credentials, and writes `results/<UTC date>T<HHMMSS>Z-<harness_sha>.jsonl` (one file per run)
plus the markdown report. Arm order is shuffled per (task, host, rep) from the seed
(`order_seed` in every row). A cell that cannot run here (auth or sandbox) stops the loop (exit 3); so does one whose credential handling failed (exit 4: `live.sh` names the row's error class only).
**Behaviour vs format (p296).** The prod-implement, prod-spec and prod-new graders tag every check `behaviour` (needs nothing the task prompt or the fixture does not state) or `format` (needs a label, shape or keyword they do not state) and emit `behaviour_pass`, `format_pass` and a `checklist` beside the unchanged `pass`; an untagged check is a grader error (`lib/checktags.py`). `report.py --score behaviour|format|pass` (default `pass`) picks the score behind success, pass^k and the verdicts, and always prints a `behaviour` column. `run.sh` keeps the answer as graded in the hidden `cells/.<cell>.raw` (default on; `EVAL_KEEP_RAW=0` off) and `regrade.py <results.jsonl> <out.jsonl>` re-grades kept cells with no model call. See `notes/cycles/2026-12-16-grader-format-bias.md`.

Pin models with `EVAL_MODEL_CLAUDE` / `EVAL_MODEL_CODEX`; `EVAL_KEEP=1` keeps a cell's `work` and the harness's own
captures/logs (never `home`, `gocache`, `celltmp`, `sbx.*`, and never a file holding the credential: see **Credential in what the harness keeps**). Not in CI; hermetic `make eval` runs in `pr.yaml` `gates` (cases needing
seatbelt/keychain print `SKIP <id> (darwin-only)`, never counted as passed). `skill_sha` /
`harness_sha`: `<sha>` clean, `<sha>+dirty` if it differs from HEAD, `unknown` if never committed.
Linux check: `docker run --rm -v <repo>:/src:ro golang:1.27-bookworm bash -c 'cp -r /src /w && cd /w && for p in $(bash benchmarks/eval/selftest.sh --parts); do bash benchmarks/eval/selftest.sh $p; done' (one part: `selftest.sh <part>`, `--parts` lists them; no part = exit 2)`.

**Python on PATH (macOS).** The pre-push guard needs a PyYAML python first on PATH (`python3 -m venv $V && $V/bin/pip -q install pyyaml`,
then `PATH=$V/bin:$PATH git push ...`; `PYTHONPATH` is ignored by `python3 -I`). `selftest.sh` supports that setup: a venv python sits
under a denied root (`/var/folders`, `/Users`), so inside a seatbelt cell its `pyvenv.cfg` is unreadable and it exits 71. The suite therefore
runs every in-cell python as `$PYBASE` (`sys._base_executable`, computed once in `selftest.sh`; the same python3 when no venv is active),
and the profile is NOT widened: the venv stays denied inside the cell. A new in-cell case must use `$PYBASE`, never `python3` from PATH.

## NOT measured
- Anything the grader does not check (style, explanation quality, breakage outside graded files).
- **Codex has no spend cap:** `max_budget_usd` binds Claude only; `timeout_s` is its only bound.
- Host CLI versions and model snapshots (drift; pin one model per host or arms are not
  comparable); built-in host instructions load in both arms. Neither host is a hard boundary.

**Kept cell answers and re-runs.** Every cell keeps its scrubbed answer under `<out minus .jsonl>/cells/` (`<out>.run/cells/` when `--out` does not end in `.jsonl`), named by a reversible percent-encoding of task, arm and rep. A kept file is never overwritten: running into an `--out` that already holds the cell writes the row with `cell_kept:false` and prints `1 cell(s) not kept: target exists -- re-run into a fresh --out` (exit code unchanged). To re-run a sweep, give it a fresh `--out` (or move the old `<out>/cells` away); the old evidence stays as it was.

## Validity gates: controls and preregistration (p313)

Rules 2 and 3 of `notes/papers/2026-12-16-eval-construct-validity.md`; findings in `notes/cycles/2026-12-16-eval-validity-gates.md`.

**Controls (rule 2).** Every task of prod-implement, prod-spec and prod-new carries `controls/positive.md` (a competent answer in plain words, written
without the skill's labels), `controls/negative.md` (a careless one) and optionally `controls/positive-<spelling>.md` (the same competent answer spelled
another plain way). `lint.sh` check (c) runs the task's grader on each, on a fresh workdir: every positive must give `behaviour_pass` true, the negative
false. A task that fails is `invalid-for-contrast` and is listed in `invalid-for-contrast.tsv` (`<skill>/<task><TAB><reason>`); lint keeps the file EXACT
(a failing task not listed, or a listed one that passes again, is a FAIL), `report.py` EXCLUDES the listed tasks from every comparison and prints the
number of excluded tasks and rows, and a prereg cannot name one. A positive that cannot pass on behaviour is a grader construct bug: it is listed in the
note, never papered over. `EVAL_LINT_CONTROLS=1|0` forces or disables the check on a root other than the real corpus.

**Preregistration (rule 3).** Before the first live call, write a `prereg.yaml` (format and checks: `lib/prereg.py`; `prereg.py template ...` prints one with the
grader digests): hypothesis, contrast (`arm` or `pressure_x_arm`), arms, host, tasks, n, score, decision_rule and the sha256 of every grader file of the tasks
(`grade.sh`, `expect.json`, `spec.json`, `hidden/**`, the skill's `_lib/**` bar selftests, `lib/checktags.py`). `lib/live.sh` and `ext-ab.sh` REFUSE a paid
run over the real corpus without `EVAL_PREREG=<file>` whose digests match the current graders and whose tasks, n, host and arms equal the run's (the check
precedes the credential check and any model call; a throwaway corpus is exempt). `report.py <results.jsonl> --prereg <file>` computes ONLY that contrast,
prints its name and the decision, and REFUSES (exit 3) a contrast that does not test the hypothesis (a hypothesis about pressure needs `pressure_x_arm`),
a digest mismatch, an incomplete run, rows of several models, or a second `--prereg` (an ADOPT is never aggregated across rules). Selftest:
`scripts/tests/eval-validity-gates-selftest.sh`.

*Stratified decision (p555).* A prereg whose rows span several `language` values is refused (never pooled). It may instead declare `strata: language` with
`decision_rule: mh-above-zero` (contrast `arm`): `report.py --prereg` then prints each language's paired 2x2 and effect and ONE combined decision from the
Mantel-Haenszel-style stratified McNemar over the per-language discordant counts (`mh_paired()`: chi2 = (B-C)^2/(B+C), exact two-sided binomial p; ADOPT/REJECT at
p <= 0.05 by the sign of B-C). The model and sandbox refusals are unchanged. Pairs are treated as independent (pairs of one task share its difficulty): a limit,
stated. Selftest: `scripts/tests/eval-strata-selftest.sh`. NOTE on `sequential_mcnemar.py`: its looks (25/50/75/100) count TOTAL pairs, the test uses only the discordant ones.

*Cumulative spend (p385).* `ext-ab.sh` keeps ONE ledger per prereg, keyed by the sha256 of the prereg's BYTES, in `benchmarks/eval/.spend/` (untracked); the gate is
`max(ledger prior, watermark) + p90 estimate <= cap`. `EVAL_SPEND_DIR=<dir>` moves that dir and is REFUSED (exit 2) unless `EVAL_SPEND_DIR_OVERRIDE=1` is also set; with
the override `ledger.py` prints the dir, the default dir's prior spend for the prereg and a warning, and ADDS the default dir's spend to the new dir's, so an override
can never lower spend. The tracked `benchmarks/eval/spend-watermarks.tsv` (`sha256<TAB>usd<TAB>date`, one row per prereg, sorted, no paths) holds the highest
cumulative spend ever recorded for each prereg: `ext-ab.sh` raises it at the end of every run (atomic write, never lowered), so an empty state dir cannot reset the
spend of a prereg whose row is in git. COMMIT the watermark with the run's results. Editing the prereg's bytes (a CRLF, one space) starts a NEW ledger AND a NEW
watermark row, visible in the git diff of `spend-watermarks.tsv` and of the prereg. The FIRST run of a prereg (no row, empty state dir) has prior 0; a run killed before `finish()` leaves no watermark row and relies on the ledger's cap counting (a started cell counts at its cap). A stray `spend-watermarks.tsv.tmp.<pid>` from a crash is never read, is removed by the next watermark write, and is git-ignored. Selftest: `scripts/tests/eval-cost-selftest.sh`.

**Compiled-language ticket tasks (p570).** `corpus/prod-implement/{rs,go}-*` are heldout ticket tasks on small Rust (std only, `cargo test --offline`) and Go
(stdlib only, `go test ./...`) services: idempotency, pagination, retry with jitter, input validation (Rust); bounded concurrency, error mapping, graceful
shutdown, a metric (Go). They are graded by `_lib/grade_build.py`, built on the verdict-safe design of the Python ticket grader: the grader NEVER imports,
links or loads the agent's code. It builds a trusted driver (`hidden/driver.{rs,go}.in`, copied into the patched tree as one extra binary target) as its own
process and runs it once per call as `driver <op> k=v ...` (argv in, ONE JSON line out); the hidden Python modules assert on that line inside the grader.
A worker that exits non-zero, passes its deadline (`GRADE_BUILD_CALL_T`, default 30 s; selftest traps only), prints over 1 MiB or anything but one
well-formed line (a forged `PASS`, a second line), or a build that fails, FAILS the calling test; every child runs in its own process group that is killed on
an overrun. Residual, as in the Python grader: `existing_tests_green` parses the toolchain runner's own summary, so a test binary can forge THAT check
(never a hidden one). The steps that run agent code go through `lib/grader_sandbox.py` (`EVAL_IMPL_SANDBOX=0` is the unconfined control run). Every task
carries `controls/{positive,negative}.md` (lint check (c)) plus `controls/forged.md` (code that prints `PASS` and exits 0) and `controls/noop.md` (the unsolved
tree as a diff); `_lib/grade_build-{py,go,rs}-selftest.sh` (one per language, shared helpers in `grade_build-selftest-lib.sh`) require noop, negative and forged to be RED on behaviour, and proves the stdout cap, the process-group kill,
the one-line rule and the two existing-test checks on `go-bounded-batch`. `_lib/mkcontrols.sh` regenerates the controls from `reference/{overlay,careless,forged,noop}`.
The tasks are in `promotion-pending.txt` until their DEV bare-arm probe is on record. The grading host needs the `cargo` and `go` toolchains.

**More ticket tasks, new bug classes (p576).** Eight further blind heldout tasks, same grader and controls, each a class the corpus did not yet hold:
`py-ttl-monotonic` (clock-skew-safe expiry), `py-etag-preconditions` (optimistic locking with HTTP preconditions), `py-batch-partial` (partial-failure batch with
per-item results); `go-ctx-timeout` (timeout and cancellation propagation, no goroutine leak), `go-config-reload` (safe reload: validate, atomic swap, copies, version),
`go-bounded-lines` (bounded-memory streaming); `rs-truncate-unicode` (char and cluster safe truncation), `rs-ranking-ties` (deterministic order and competition ranks).
`grade_build.py` gained `--lang python`: the driver (`hidden/driver.py.in`) is copied to `zzhidden/main.py` in the patched tree (its own directory, so a module in the
tree's root cannot shadow the stdlib the driver imports) and run as `python3 -B zzhidden/main.py <op> k=v ...`; the existing tests run with `unittest` discovery over `tests/`
(summary `Ran N tests` + `OK`). Same protocol, same caps, same one-line rule. Pending until their DEV probe is on record, like the others.

## Provenance of a row (p343)

Every row written by `run.sh` (so by `lib/live.sh` and `ext-ab.sh`) carries `provenance` (`lib/provenance.py`): `repo_commit` + `repo_dirty`,
`grader_digests` and their one `grader_digest` (the sha256 of every grader file of the task, `lib/prereg.py`'s digest), `skill_tree` (the arm's skill
tree hash, the installed snapshot's for an `ext-*` arm, null for `bare`), `host_cli` (`claude --version` / `codex --version`, captured once per run
through `EVAL_PROV_CACHE`), `model_requested`, `model_used` (only when the CLI's JSON reports it), `prereg` (repo-relative path or base name, plus digest)
and `harness_version`. Never recorded: a token, an environment value, a path under the home. `report.py` prints the summary first and refuses mixed
grader digests within one task unless `--allow-mixed`; `regrade.py` stamps the current grader digest and keeps the old one in `regraded_from`.

## Sequential stopping rule (prereg template section, p378)

For a paired pass/fail contrast that may stop early, copy this block into the prereg BEFORE the first live call, with the values fixed. Tool and numbers:
`benchmarks/eval/sequential_mcnemar.py` (`--design --check` recomputes the operating characteristics by exact DP; `decide --pairs <file>` returns
CONTINUE / STOP-EFFICACY / STOP-FUTILITY / FINAL), selftest `scripts/tests/sequential-mcnemar-selftest.sh`, design and caveats in
`notes/cycles/2026-12-17-sequential-eval.md`.

```yaml
sequential:
  test: exact McNemar = two-sided exact binomial sign test of w vs w+l on the discordant pairs (w = B passes and A fails, l = the reverse; ties dropped)
  looks: [25, 50, 75, 100]            # completed pairs; NO look outside this schedule; a data or infrastructure failure is replayed, not dropped
  efficacy_bounds: [0.0007, 0.0075, 0.0225, 0.0599]   # stop for efficacy at look k iff p <= bound k; total two-sided type I <= 0.05 (q = 0.2..0.6, futility ignored)
  futility: {25: "w-l <= 0", 50: "w-l <= 1"}           # non-binding (it can only lower alpha); none at 75
  at_last_look: "no efficacy = FINAL, inconclusive; reported as such, never rerun"
  pair_order: "fixed seeded shuffle of the task pool, written here; tasks beyond the pool are named here with their source"
  assumed_discordance_q: "<write it; measure it on the pilot>"
  design_check: "python3 -I -B benchmarks/eval/sequential_mcnemar.py --design --check  # sha256 of the script written here"
```

A slipped look (60 pairs instead of 50) voids these bounds: switch to a spending function and recompute, do not reuse them.

*Held-out power plan (p647, 2026-12-21).* `power_plan_p647.py` sizes the 96-task held-out A/B (required n, cost against the USD 125 cap, CMH stratification); note `notes/cycles/2026-12-21-heldout-power-plan.md`, frozen prereg `prereg/2026-12-21-heldout-skill-vs-superpowers.yaml`, selftest `scripts/tests/power-plan-p647-selftest.sh`.

**Grader sandbox scope (p777).** macOS `--no-network`: `(deny network*)`, default-deny mach-lookup (empty allowlist), `(deny lsopen)`, no exec of open/osascript. Linux (landlock_exec.py): Landlock + seccomp (no socket() of ANY family, AF_UNIX included, so no pathname or abstract unix connect, e.g. to the systemd user manager that could start a process outside the cgroup; socketpair stays for SOCK_STREAM/SOCK_SEQPACKET only (a DGRAM end could sendto a pathname); Landlock ABI 9 RESOLVE_UNIX also handled where the kernel has it, unverified; no io_uring/TIOCSTI/memfd/shmget/setsid/setpgid), RLIMIT_AS PER PROCESS, RLIMIT_NPROC (per uid, absolute base taken once per grader process), the step stays in the grader's process group and every timeout goes through `grader_sandbox.kill_step`/`run_step` (killpg). AGGREGATE memory and tasks (cgroup v2, p-cgcap): enforced ONLY where the grader's own user has a writable, delegated cgroup v2 subtree with the memory and pids controllers (systemd user session `user@UID.service`, `systemd-run --user --scope -p Delegate=yes`, or a root-delegated subtree; detection in `grader_sandbox.cgroup_parent`, requires the grader's OWN cgroup to be writable, with memory+pids delegated and no other process in it: the grader moves into a leaf, `eval-grader-<pid>` is made beside it; a writable ancestor is NEVER used, since it may carry memory.max/pids.max/cpu.max the step would escape; anything else is the fallback). There each step gets its own child cgroup, created by `landlock_exec.py --cgroup-parent` BEFORE it confines itself: `memory.max` 4096 MiB (`EVAL_GRADER_CG_MEM_MB`; a cold go test of the largest fixture peaks at 330 MiB), `memory.swap.max` 0, `memory.oom.group` 1 (an OOM kills the whole step), `pids.max` 1024 (`EVAL_GRADER_CG_PIDS`); `kill_step`/`run_step`/atexit write `cgroup.kill` (else SIGKILL of cgroup.procs) and rmdir. `EVAL_GRADER_CGROUP=0` disables it. WITHOUT a delegated cgroup (a default container: /sys/fs/cgroup read-only; macOS has no cgroups at all) the limits above are unchanged and ONE stderr line per process says "aggregate memory is NOT enforced on this host (reason)": worst case about MAX_PROCS x MAX_AS_MB of address space. Selftest g28 28za-28zc (delegated: A off, R on; SKIPPED with an explicit reason where no delegation exists, CI included) and 28ze/28zd (placement decision on a fake cgroup tree; fallback). KNOWN GAP: the GitHub runner has no delegated cgroup for the job user and the sudo harness that would make one was never proven, so it was removed: the delegated path (28za-28zc) is not run in CI; only a host with a natural delegation runs it. Proven locally: the fallback, the placement rules (fake tree) and the AF_UNIX refusal in a default Linux container (read-only /sys/fs/cgroup). Not enforced: tmpfs file data where there is no cgroup, and below Landlock ABI 6 signal isolation is a best-effort seccomp denylist (caller pid/pgid/-1 only; not the caller's non-main thread TIDs or other same-uid processes). Follow-ups: own PID namespace or separate uid for the step, or require ABI >= 6; per-run `--rw` tree for grade_synth (not checked).
