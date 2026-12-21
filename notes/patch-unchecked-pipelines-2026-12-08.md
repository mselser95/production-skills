# Patches as text: gates that read a pipeline without checking its status (2026-12-08)

Context: in `ps-ci:26.04` `sort` is uutils and aborts (rc 134) when it cannot spawn a thread (a pids limit near
the ~600 peak of `make check-fast`). Its output is then empty or partial. Fixed in #243 (host-vocabulary,
template-digest) and the PR from branch b107 (brand-strings, policy-coverage, row-vacuity-sweep).

## `_shared/probes/probe-wiring.sh` (registration surface; apply with the next registration change)
Replace `mapfile -t PROBES < <(find "$PROBE_DIR" -name '*.sh' -type f | sort)` with:

    find_out=$(find "$PROBE_DIR" -name '*.sh' -type f | sort; exit "${PIPESTATUS[1]}"); frc=$?
    (( frc == 0 )) || { echo "probe-wiring: sort aborted (rc $frc): the container's pids limit is probably too low (give --pids-limit 2048); a partial list is not a result" >&2; exit 2; }
    mapfile -t PROBES <<<"$find_out"

Same for the SURFACES block (`} | sort -u` near :66) and the GLOBS pipeline near :309.

## `_shared/probes/verify-standard.sh` (PROTECTED: needs an owner-approved digest bump)
Lines ~1137-1140: `comm` fed by `sort -u` process substitutions FAILS OPEN (an aborted sort shrinks
`suite_missing`). Replace each `<(sort -u <<<"$x")` with a prior `x_sorted=$(sort -u <<<"$x") || sort_abort`
and `comm ... <(printf '%s\n' "$x_sorted")`; capture each comm result as `v=$(comm ...) || sort_abort`; define
`sort_abort() { echo "verify-standard: sort aborted: the container's pids limit is probably too low (--pids-limit 2048)" >&2; exit 2; }`.
Same shape near 1555, 1618, 2036, 2179, 2284.

## Proposed hygiene rule (PROTECTED gate: with the same bump)
Flag a command substitution, redirect or `mapfile` fed by a pipeline whose LAST stage is `sort`, `uniq`, `comm`
or `awk` when no `PIPESTATUS` read, `|| die` or explicit rc read follows, in a non-selftest file under
`_shared/probes` or `scripts`. Rough grep today: 47 sites in 12 files (verify-standard 32); the count includes
sites already fixed, because a regex cannot see the status reads: the real rule must recognise them.

## `_shared/probes/row-vacuity-sweep.sh` (mirrored in the PROTECTED template)
The fix is in `notes/patch-row-vacuity-sweep-2026-12-08.patch`. `install.sh` keeps a `mirrors=(...)` list and refuses "source drift", and
`prod-new/template/scripts/row-vacuity-sweep.sh` mirrors this probe. To land: apply the patch, copy the probe over the mirror (a plain copy),
regenerate the digest with `make template-digest`. Needs the owner (digest bump).
