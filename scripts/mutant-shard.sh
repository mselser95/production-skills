#!/usr/bin/env bash
# mutant-shard.sh -- SOURCED by a selftest's --mutations / --mutants loop to run a SHARD of its mutants.
#   MUTANT_SHARD=i/n          run only the mutants whose ordinal (0-based, in table order) satisfies ordinal % n == i
#   MUTANT_SHARD_MANIFEST=f   append one line per mutant the loop met: "<ordinal>\t<id>\t<run|skip>" (ALL mutants, so the
#                             caller can prove the shards' union is the whole table, each mutant once)
# Neither set: every mutant runs and nothing is written (the suite behaves exactly as before).
# Call `mutant_shard_take <id> || continue` at the TOP of the loop body, before any other filter (an ONLY list must not
# move the ordinals). The counter lives in the caller's shell, so the loop must not run in a pipeline subshell.
# derived-from: scripts/ci-mutation-shard.sh header -- candidate, pinning: false, ttl: 2027-06-30
MSH_IDX=${MSH_IDX:-0}
mutant_shard_valid() { # "i/n" -> 0 when both are plain decimals with 0 <= i < n (a malformed spec must never select "everything" or "nothing" quietly)
  local si=${1%/*} sn=${1#*/}
  case $1 in */*) ;; *) return 1 ;; esac
  case $si$sn in ''|*[!0-9]*) return 1 ;; esac
  [ ${#si} -le 9 ] && [ ${#sn} -le 9 ] && [ "$sn" -ge 1 ] && [ "$si" -lt "$sn" ]
}
mutant_shard_take() { # id -> 0 = run this mutant, 1 = another shard's
  local id=$1 idx=$MSH_IDX sel=run si sn
  MSH_IDX=$((idx + 1))
  if [ -n "${MUTANT_SHARD:-}" ]; then
    if mutant_shard_valid "$MUTANT_SHARD"; then
      si=${MUTANT_SHARD%/*}; sn=${MUTANT_SHARD#*/}
      [ $((idx % sn)) -eq "$si" ] || sel=skip
    else sel=skip; fi # malformed: run nothing; the runner's accounting then fails the leg (not-run)
  fi
  [ -z "${MUTANT_SHARD_MANIFEST:-}" ] || printf '%s\t%s\t%s\n' "$idx" "$id" "$sel" >> "$MUTANT_SHARD_MANIFEST"
  [ "$sel" = run ]
}
