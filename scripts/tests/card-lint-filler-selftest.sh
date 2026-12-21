#!/usr/bin/env bash
# card-lint-filler-selftest.sh -- the banned-filler check of scripts/card-lint.py: a padded card fails, a clean card passes, filler
# does not buy the length minimums, one card mutation per filler class goes RED, and one lint mutant per class lets its card through.
# Hermetic (private temp dir, no network). Optional $1 = another copy of card-lint.py. Final line: "<N> ok" (exit 0) or "<M> failed" (exit 1).
# Provenance: candidate (ttl 2027-03-31); behaviour pinned to the STATE.md 2026-12-07 debt "card-lint minimum-length rule invites padding".
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lint="${1:-$here/scripts/card-lint.py}"
fxd="$here/scripts/tests/fixtures/card-lint"
fx="$fxd/ok"; idx="$fxd/index.tsv"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/card-lint-filler.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
cd "$tmp" || exit 2
card=cache-aside-invalidation.md
pass() { ok=$((ok + 1)); }
fail() { bad=$((bad + 1)); echo "FAIL $1"; }
fresh() { rm -rf "${tmp:?}/$1"; mkdir -p "$tmp/$1"; cp "$fx"/*.md "$tmp/$1"/; }
# lintout DIR [lint]: prints "<rc> <output>"
lintout() { local o rc; o="$(python3 -I -B "${2:-$lint}" "$1" --index "$idx" --modules "$here/prod-new/modules" 2>&1)"; rc=$?; printf '%s\n%s' "$rc" "$o"; }
# want_red NAME DIR WANT: rc 1 and WANT in the output
want_red() { local o; o="$(lintout "$2")"; if [ "$(head -n1 <<<"$o")" = 1 ] && grep -qF -- "$3" <<<"$o"; then pass; else fail "$1: wanted rc 1 with '$3', got: $(head -c 300 <<<"$o")"; fi; }
want_green() { local o; o="$(lintout "$2" "${3:-}")"; if [ "$(head -n1 <<<"$o")" = 0 ]; then pass; else fail "$1: wanted rc 0, got: $(head -c 300 <<<"$o")"; fi; }
# mut NAME PYEXPR: apply a python str replace "old"->"new" to the card, asserting it applied
mut() {
  fresh "$1"
  FILE="$tmp/$1/$card" OLD="$2" NEW="$3" python3 -I -B -c '
import os,sys
f=os.environ["FILE"]; s=open(f).read(); o=os.environ["OLD"]
if o not in s: sys.exit(3)
open(f,"w").write(s.replace(o,os.environ["NEW"],1))' || { fail "$1: mutation not applied"; return 1; }
}
trade='A delete-based scheme costs one extra database read per write and avoids the race of two writers storing different values.'
alt_none_card() { # NAME EXPLANATION: a card with `alternatives: none` and the given explanation
  fresh "$1"
  FILE="$tmp/$1/$card" EXPL="$2" python3 -I -B -c '
import os,re
f=os.environ["FILE"]; s=open(f).read()
s=s.replace("related: replication-lag-reads\n","related: replication-lag-reads\nalternatives: none\n",1)
s=re.sub(r"## Alternatives\n.*\Z","## Alternatives\n"+os.environ["EXPL"]+"\n",s,flags=re.S)
open(f,"w").write(s)'
}

# 1-2 clean cards pass
fresh clean; want_green "clean fixture cards pass" "$tmp/clean"
o="$(lintout "$tmp/clean")"; if grep -qF 'card-lint: 2 ok' <<<"$o"; then pass; else fail "clean summary line"; fi
alt_none_card clean-none "Every option in this tree is a different storage engine and none of them is a substitute for a cache in front of one."
want_green "clean alternatives-none explanation of 10+ real words passes" "$tmp/clean-none"

# 3 padded card fails
mut padded "$trade" "$trade It is important to note that, in order to be safe, as mentioned above, the delete is the whole design." && want_red "padded card fails" "$tmp/padded" "filler"

# 4-7 one mutation per filler class
mut cls-phrase "$trade" "$trade As mentioned above the delete wins." && want_red "class phrase" "$tmp/cls-phrase" "filler phrase 'as mentioned above'"
mut cls-phrase2 "$trade" "$trade We cache in order to save reads." && want_red "class phrase in order to" "$tmp/cls-phrase2" "filler phrase 'in order to'"
mut cls-lorem "$trade" "$trade Lorem ipsum dolor sit amet." && want_red "class lorem ipsum" "$tmp/cls-lorem" "filler phrase 'lorem ipsum'"
mut cls-run "$trade" "$trade The cache cache cache is fast." && want_red "class run of one word" "$tmp/cls-run" "the word 'cache' repeated 3 times in a row"
mut cls-sent "$trade" "$trade
$trade" && want_red "class repeated sentence" "$tmp/cls-sent" "sentence repeated within the card"
# the same bullet text repeated under different tags is one sentence said twice (tags are not prose)
mut tagged-twice "Delete the cached key on write and let the next read refill it. [cite: paper:memcache-at-scale] [tools: cache-memcached]" \
  "Delete the cached key on write and let the next read refill it. [cite: paper:memcache-at-scale] [tools: cache-memcached]
- Delete the cached key on write and let the next read refill it. [cite: paper:memcache-at-scale] [tools: cache-redis]" && want_red "same bullet twice under different tags" "$tmp/tagged-twice" "sentence repeated within the card"

# 8-10 length met only with filler fails
alt_none_card pad-none "In order to be clear it is important to note that, as mentioned above, this stays so."
want_red "alternatives-none explanation of 16 words, 11 of them filler, fails the 10-word minimum" "$tmp/pad-none" "10+ word"
alt_none_card pad-none-run "Nothing nothing nothing nothing nothing nothing nothing nothing nothing nothing nothing nothing here."
want_red "alternatives-none met by a run of one word fails" "$tmp/pad-none-run" "10+ word"
mut pad-own "[own: the lease length is our heuristic, tune per refill cost]" "[own: very very very very very very]" && want_red "own reason of 6 words, a run of one word, fails the 5-word minimum" "$tmp/pad-own" "reason under 5 words"
mut pad-own2 "[own: the lease length is our heuristic, tune per refill cost]" "[own: in order to as mentioned above]" && want_red "own reason made of filler phrases fails the 5-word minimum" "$tmp/pad-own2" "reason under 5 words"
mut real-own "[own: the lease length is our heuristic, tune per refill cost]" "[own: the lease is our guess]" && want_green "own reason of 5 real words passes" "$tmp/real-own"

# 11-14 one lint mutant per class: with that class removed the matching padded card passes (so the check is what catches it)
lm() { # NAME SED-EXPR
  sed "$2" "$lint" > "$tmp/$1.py"; if cmp -s "$tmp/$1.py" "$lint"; then fail "$1: lint mutation not applied"; return 1; fi
}
lm no-phrase 's/^FILLER_BANNED = \[.*/FILLER_BANNED = ["zzqq-never"]/;/^                 "as stated above"/d'
python3 -I -B -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$tmp/no-phrase.py" 2>/dev/null || fail "no-phrase mutant is not valid python"
lm no-run 's/^FILLER_RUN_RE = .*/FILLER_RUN_RE = re.compile(r"(?!)")/'
lm no-sent 's/^FILLER_SENT_MIN = 4/FILLER_SENT_MIN = 9999/'
lm no-strip 's/^    return FILLER_RUN_RE.sub(" ", FILLER_PHRASE_RE.sub(" ", text))/    return text/'
want_green "mutant without the phrase class lets the in-order-to card through" "$tmp/cls-phrase2" "$tmp/no-phrase.py"
want_green "mutant without the run class lets the run card through" "$tmp/cls-run" "$tmp/no-run.py"
want_green "mutant without the repeated-sentence class lets the repeat card through" "$tmp/cls-sent" "$tmp/no-sent.py"
o="$(lintout "$tmp/pad-none" "$tmp/no-strip.py")"
if grep -qF '10+ word' <<<"$o"; then fail "mutant that does not strip filler still fails the 10-word minimum"; else pass; fi

echo "$ok ok"
if [ "$bad" -gt 0 ]; then echo "$bad failed"; exit 1; fi
exit 0
