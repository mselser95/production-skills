# Pending patch: the probe lock in verify-standard.sh (needs the owner's digest bump)

Status 2026-12-08: NOT applied. `_shared/probes/verify-standard.sh` and `prod-new/template/scripts/verify-standard.sh`
are byte-identical (enforced by `install.sh:447` mirrors list and by `prod-new/TEMPLATE-DIGEST` via
`scripts/template-digest.sh`). The template copy is digest-protected: a human must authorise the bump.

Why: `mkdir "$LOCK"` at :295 is the mutex that keeps two probes off one checkout. `mkdir` from uutils coreutils
(Ubuntu 25.10+/26.04, incl. `ps-ci:26.04`) can report success to several racing callers (38-46% of trials). A
double acquire means two probes mutate production source at once and one probe's restore and EXIT cleanup undo
the other's state.

Patch for BOTH copies (identical), prepared by the b40 agent, not race-tested on this file (same primitive and
pre-check as the proven install.sh lock, PR #161):

    @@ -292,9 +292,12 @@
     _locked=0
    -for _ in $(seq 1 "${PROBE_LOCK_TRIES:-120}"); do mkdir "$LOCK" 2>/dev/null && { _locked=1; break; }; sleep 5; done
    +# The lock is a FILE taken by an exclusive create (noclobber opens with O_EXCL), not `mkdir`: uutils mkdir can report success to several racers.
    +# The existence test comes first because noclobber refuses only a REGULAR file: a FIFO planted here would hang the open.
    +for _ in $(seq 1 "${PROBE_LOCK_TRIES:-120}"); do [[ ! -e "$LOCK" && ! -L "$LOCK" ]] && ( set -C; : >"$LOCK" ) 2>/dev/null && { _locked=1; break; }; sleep 5; done
    -... Remove the directory if no probe is running." >&2
    +... Remove the file if no probe is running." >&2
    -trap 'restore_mutations; rmdir "$LOCK" 2>/dev/null' EXIT INT TERM
    +trap 'restore_mutations; rm -f "$LOCK"' EXIT INT TERM

Also: comments "lock dir" -> "lock file" at :141 and :284. Other reader of `$LOCK`: `_shared/probes/shard-selftest.sh:221-226`
(`mkdir "$lock"` -> `( set -C; : >"$lock" )`; both `[[ -d "$lock" ]]` -> `-f`; `rmdir "$lock" 2>/dev/null` -> `rm -f "$lock"`).

After applying to both copies, `scripts/template-digest.sh --write` gave (in a container):
- `scripts/verify-standard.sh: 61dc9ef0be6ca23d1f5b0ff9a1e603ceca7040b16d0024c12a086bc288e66cad`
- template digest `ffd556a1f0864b861827e2fb8546ff90bbc7fa618053f625795c706483b9a94b` (short `ffd556a1f086`, was `b58d50722c3e`)
Recompute before use: master may have moved.

To do when authorised: apply, race-test the extracted acquire in `ps-ci:26.04` (8 takers x 300), run
`_shared/probes/shard-selftest.sh` and the verify-standard selftests, bump the digest, Opus read, PR.
