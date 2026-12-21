#!/usr/bin/env bash
# template-digest.sh — give the vended template a VERSION, and make a change to
# it something a human has to acknowledge.
#
# --write RESIDUAL (CWE-59): the symlink/directory checks and the mv are not one atomic step; only a
# concurrent same-uid process can win that race (docs/adr/0007-safe-file-writes.md, proposed).
#
# TWO GAPS, ONE MECHANISM.
#
# 1. CONSUMERS COULD NOT PIN A VERSION. A scaffolded repo records which files it
#    vendored and what each hashed, and for the version it records
#    `stamped_from: production-skills@unknown`. Not sometimes -- ALWAYS, and by
#    construction: the stamper resolved it with `git -C
#    ${CLAUDE_CONFIG_DIR}/skills/prod-new rev-parse HEAD`, and that directory is
#    a hash-verified COPY made by install.sh, not a git work tree. Measured
#    2026-08-30: `fatal: not a git repository`. A field that looks answered and
#    says nothing is worse than an absent one.
#
# 2. NOTHING CHECKED THE PRODUCER SIDE. `check-template-drift.sh` runs in the
#    scaffolded repo and answers "am I behind?". Here, in the repo that MOVES the
#    template, nothing asked "did the vended surface just change?" -- so it could
#    change in a commit nobody labelled as touching downstream repos.
#
# The version is a CONTENT DIGEST over the vendored set, not a tag or a hand-kept
# number, for one reason: a number somebody has to remember to bump is a number
# that goes stale silently, and a stale version is the same lie as `unknown`
# wearing a plausible face. A digest cannot be forgotten -- change a vendored
# file and it changes.
#
# THE FILE LIST IS EXTRACTED FROM stamp-template-provenance.sh, never copied.
# Two lists of the same thing is a denominator that rots: one grows, the other
# does not, and the check silently covers less than it claims.
#
# Usage:
#   template-digest.sh            compare the committed digest against reality (gate)
#   template-digest.sh --write    recompute and write it (after a reviewed change)
# Exit: 0 in step · 1 the vended surface moved · 2 refused to answer
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.." || exit 2

STAMPER="prod-new/template/scripts/stamp-template-provenance.sh"
TPL="prod-new/template"
DIGEST_FILE="prod-new/TEMPLATE-DIGEST"

[[ -r "$STAMPER" ]] || { echo "template-digest: cannot read $STAMPER" >&2; exit 2; }

mapfile -t FILES < <(sed -n '/^VENDORED=(/,/^)/p' "$STAMPER" \
  | grep -vE '^VENDORED=\(|^\)' | sed 's/#.*//' | tr -d ' \t' | grep -v '^$')

if (( ${#FILES[@]} == 0 )); then
  echo "template-digest: extracted ZERO vendored files from $STAMPER." >&2
  echo "  A digest over nothing is a constant that never changes, which would report" >&2
  echo "  'in step' for every future edit to the template. Refusing." >&2
  exit 2
fi

# MISSING FILES ARE A FAILURE, not a skipped line. A vendored file that no longer
# exists means the list and the tree disagree, and hashing what remains would
# produce a digest that looks fine while describing a set nobody has.
missing=()
for f in ${FILES[@]+"${FILES[@]}"}; do [[ -f "$TPL/$f" ]] || missing+=("$f"); done
if (( ${#missing[@]} > 0 )); then
  echo "template-digest: ${#missing[@]} vendored file(s) named in $STAMPER do not exist:" >&2
  printf '  missing: %s\n' ${missing[@]+"${missing[@]}"} >&2
  echo "  Either the file moved and the list is stale, or it was deleted and downstream" >&2
  echo "  repos still vendor it. Both need a human." >&2
  exit 2
fi

# Sorted by path so the digest depends on CONTENT and membership, never on the
# order somebody happened to type the list in.
# The sort is CHECKED: the Rust coreutils sort panics (SIGABRT, rc 134) when it cannot start a thread under a low container --pids-limit, and an empty or partial
# list would hash to a digest of nothing: a false red on a check, and a bogus digest WRITTEN by --write. One sorted list, used by all three loops below.
SORTED=$(printf '%s\n' ${FILES[@]+"${FILES[@]}"} | sort); sort_rc=$?
if (( sort_rc != 0 )) || (( $(printf '%s\n' "$SORTED" | wc -l) != ${#FILES[@]} )); then
  echo "template-digest: sort aborted (rc $sort_rc): the container's pids limit is probably too low (check-fast peaks near 600 processes and threads: give the container --pids-limit 2048); a partial list is not a result, nothing was written" >&2
  exit 2
fi
# EVERY HASH IS BUILT FIRST, IN MEMORY, AND VALIDATED: under the same process limit a failed fork or spawn gives an EMPTY hash, which a `$(shasum | awk)` hands on
# silently (a digest of nothing, empty per-file entries, or an empty value that "matches" nothing). Each hash must come from a zero exit and look like 64 hex digits,
# and exactly as many must exist as files are listed; otherwise exit 2 naming the program and its status, before anything is written or compared.
HEX64='^[0-9a-f]{64}$'
hash_fail() { echo "template-digest: $1 failed ($2): a hash that cannot be computed is not a result (a spawn failure under a low pids limit looks like this); nothing was written" >&2; exit 2; }
HP=(); HH=(); LINES=""
for f in $SORTED; do
  out=$(shasum -a 256 "$TPL/$f" 2>/dev/null); rc=$?
  h=${out%% *}
  (( rc == 0 )) || hash_fail "shasum on $f" "status $rc"
  [[ "$h" =~ $HEX64 ]] || hash_fail "shasum on $f" "output is not a 64-digit hash: '${out:0:40}'"
  HP+=("$f"); HH+=("$h"); LINES+="$h  $f"$'\n'
done
(( ${#HH[@]} == ${#FILES[@]} )) || hash_fail "hashing" "${#HH[@]} hashes for ${#FILES[@]} files"
out=$(printf '%s' "$LINES" | shasum -a 256 2>/dev/null); rc=$?
digest=${out%% *}
(( rc == 0 )) || hash_fail "shasum on the file list" "status $rc"
[[ "$digest" =~ $HEX64 ]] || hash_fail "shasum on the file list" "output is not a 64-digit hash: '${out:0:40}'"
short="${digest:0:12}"

if [[ "${1:-}" == "--write" ]]; then
  # built into a sibling temp file and moved into place: a failure leaves the existing file byte-identical and no temp behind
  # mktemp: a UNIQUE name made with an exclusive create in the digest's own directory, so two concurrent --write runs never share a temp, one run's trap never deletes
  # the other's, and a symlink planted at a predictable name is never followed
  # CWE-59: refuse when the digest or any directory above it (inside the repo) is a symlink; the file's mode is kept across the replace
  acc=""
  for part in ${DIGEST_FILE//\// }; do
    acc="${acc:+$acc/}$part"
    if [[ -L "$acc" ]]; then echo "template-digest: refusing to write: $acc is a symlink (CWE-59); nothing was written" >&2; exit 2; fi
  done
  if [[ -d "$DIGEST_FILE" ]]; then echo "template-digest: refusing to write: $DIGEST_FILE is a directory; nothing was written" >&2; exit 2; fi
  want_mode=644
  if [[ -f "$DIGEST_FILE" ]]; then want_mode=$(stat -c %a "$DIGEST_FILE" 2>/dev/null || stat -f %Lp "$DIGEST_FILE" 2>/dev/null || echo 644); fi
  tmp_out=$(mktemp "$DIGEST_FILE.XXXXXX") || { echo "template-digest: cannot create a temp file beside $DIGEST_FILE (the existing file is untouched)" >&2; exit 2; }
  trap 'rm -f "$tmp_out"' EXIT
  chmod "$want_mode" "$tmp_out" 2>/dev/null || true
  {
    printf '# TEMPLATE DIGEST — the version a scaffolded repo pins to.\n'
    printf '#\n'
    printf '# Generated by scripts/template-digest.sh --write. Do not hand-edit: it is a\n'
    printf '# content hash over the %d files stamp-template-provenance.sh declares as\n' "${#FILES[@]}"
    printf '# vendored, sorted by path. Editing it by hand certifies a template nobody has.\n'
    printf '#\n'
    printf '# When this changes, EVERY repo scaffolded from an older template is behind.\n'
    printf '# That is the point: the change has to be acknowledged in the commit that\n'
    printf '# makes it, rather than discovered by whoever scaffolds next.\n'
    printf 'digest: %s\n' "$digest"
    printf 'short: %s\n' "$short"
    printf 'files: %d\n' "${#FILES[@]}"
    printf 'per_file:\n'
    i=0; while (( i < ${#HP[@]} )); do printf '  %s: %s\n' "${HP[i]}" "${HH[i]}"; i=$((i + 1)); done
  } > "$tmp_out" && mv -f "$tmp_out" "$DIGEST_FILE" || { echo "template-digest: could not write $DIGEST_FILE (the existing file is untouched)" >&2; exit 2; }
  echo "template-digest: wrote $DIGEST_FILE -- $short over ${#FILES[@]} vendored file(s)"
  exit 0
fi

if [[ ! -f "$DIGEST_FILE" ]]; then
  echo "template-digest: no $DIGEST_FILE -- the vended template has no version," >&2
  echo "  so no scaffolded repo can pin one. Run: make template-digest" >&2
  exit 1
fi

recorded=$(awk '/^digest:/{print $2}' "$DIGEST_FILE")
[[ -n "$recorded" ]] || { echo "template-digest: $DIGEST_FILE has no digest: line" >&2; exit 2; }

if [[ "$recorded" == "$digest" ]]; then
  echo "template-digest: in step -- $short over ${#FILES[@]} vendored file(s)"
  exit 0
fi

echo "template-digest: THE VENDED TEMPLATE CHANGED and the digest was not updated." >&2
echo "  recorded: ${recorded:0:12}" >&2
echo "  actual:   $short" >&2
# NAME THE FILES, because a digest that only says "something moved" sends the
# reader to diff sixteen files by hand. The per_file block exists for exactly
# this moment.
# A DIGEST FILE WITH NO per_file BLOCK cannot name anything, and saying so is the
# honest answer. Without this guard every file reads as ADDED -- `was` is empty
# for all of them -- so an old digest produced a list of sixteen bogus additions
# that hid the one real change. Found by mutating this script and watching the
# selftest's ADDED case pass for the wrong reason.
if ! grep -q '^per_file:' "$DIGEST_FILE" 2>/dev/null; then
  echo "    (this digest predates the per_file block, so which files moved cannot be" >&2
  echo "     named -- regenerate with \`make template-digest\` to get that back)" >&2
  echo "  Every repo scaffolded from the previous template is now behind." >&2
  exit 1
fi

changed=0; i=0
for f in $SORTED; do
  was=$(grep -E "^  $(printf '%s' "$f" | sed 's/[][\.*^$/]/\\&/g'): " "$DIGEST_FILE" 2>/dev/null | awk '{print $2}')
  now=${HH[i]}; i=$((i + 1))
  if [[ -z "$was" ]]; then
    echo "    ADDED    $f" >&2; changed=$((changed+1))
  elif [[ "$was" != "$now" ]]; then
    echo "    CHANGED  $f  ${was:0:12} -> ${now:0:12}" >&2; changed=$((changed+1))
  fi
done
# capture, then match: `printf | grep -qxF` under pipefail reads a MATCH as a miss
# when the writer takes SIGPIPE (gate-hygiene-fitness GREPQ-UNDER-PIPEFAIL)
files_text=$(printf '%s\n' ${FILES[@]+"${FILES[@]}"})
while IFS= read -r rec; do
  [[ -n "$rec" ]] || continue
  grep -qxF "$rec" <<<"$files_text" || { echo "    REMOVED  $rec" >&2; changed=$((changed+1)); }
done < <(sed -n '/^per_file:/,$p' "$DIGEST_FILE" | grep -E '^  [^ ]+: ' | sed 's/^  //; s/:.*//')
(( changed > 0 )) || echo "    (no per-file difference found -- the recorded digest predates the per_file block)" >&2
echo "  Every repo scaffolded from the previous template is now behind. Acknowledge it" >&2
echo "  in this commit: run \`make template-digest\` and say in the message what" >&2
echo "  downstream repos have to do about it." >&2
exit 1
