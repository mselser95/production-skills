#!/usr/bin/env bash
# card-single-source-selftest.sh -- the "# max-single-source: N" ratchet of scripts/card-coverage.sh: a card citing exactly one
# distinct source (header + Choose/Avoid cites) counts; the count may fall, never rise past N. Fixture: the two card-lint "ok" cards
# (both single-source, count 2). Then mutations of the script (asserted applied) that must turn a case RED.
# Optional $1 = another copy of card-coverage.sh. Final line: "<N> ok" (exit 0), else "<M> failed" and exit 1.
# provenance: candidate (new behaviour, ratchet pinned at the measured 81 on origin/master), ttl 2027-03-31, pinning: true
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
script="${1:-$here/scripts/card-coverage.sh}"
lint="$here/scripts/card-lint.py"
fx="$here/scripts/tests/fixtures/card-lint"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/card-single-source.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
T=$'\t'
good() { ok=$((ok + 1)); }
QUIET=0
no() { bad=$((bad + 1)); [ "$QUIET" = 1 ] || echo "FAIL: $1"; }
mods="$tmp/modules"
for m in db-postgres cache-memcached cache-redis orphan-mod; do mkdir -p "$mods/$m"; printf '{"id": "%s"}\n' "$m" > "$mods/$m/module.json"; done
EXP="$(python3 -I -c 'import datetime;print((datetime.date.today()+datetime.timedelta(days=30)).isoformat())')"
TODAY="$(python3 -I -c 'import datetime;print(datetime.date.today().isoformat())')"
# tree NAME [SINGLE-LINE ratchet extra]: two single-source cards, a ratchet with max-thin 2 and the given extra line
tree() {
  local d="$tmp/$1"; rm -rf "$d"; mkdir -p "$d"; cp "$fx"/ok/*.md "$d"/
  printf '# max-filler: 0\n# max-thin: 2\n# max-header-unbacked: 0\n%s\n' "${2:-}" > "$d/ratchet.tsv"
  cp "$fx/index.tsv" "$d/index.tsv"; printf 'ddia2:ch09%sConsistency\n' "$T" >> "$d/index.tsv"
  { echo "# max-rows: 2"
    printf 'source%sddia2:ch09%smselser%sno card yet%s%s\n' "$T" "$T" "$T" "$T" "$EXP"
    printf 'module%sorphan-mod%smselser%sno card names it yet%s%s\n' "$T" "$T" "$T" "$T" "$EXP"; } > "$d/coverage-ledger.tsv"
}
SCR="$script"
run() {
  local name="$1" rc="$2" want="$3" d="$4" out got; shift 4
  out="$(env -u GITHUB_ACTIONS CI= LC_ALL=C TZ=UTC bash "$SCR" --cards "$d" --index "$d/index.tsv" --ledger "$d/coverage-ledger.tsv" --ratchet "$d/ratchet.tsv" --base-ratchet "$d/ratchet.tsv" --base-ledger "$d/coverage-ledger.tsv" --modules "$mods" --lint "$lint" --today "$TODAY" "$@" 2>&1)"; got=$?
  local w okw=1; while IFS= read -r w; do grep -qF -- "$w" <<<"$out" || okw=0; done <<<"${want//|||/$'\n'}"
  if [ "$got" = "$rc" ] && [ "$okw" = 1 ]; then good; else no "$name: rc=$got (want $rc) want '$want' got: $(tr '\n' '|' <<<"$out" | cut -c1-700)"; fi
}
nolines() { # NAME DIR WORD: the run's output must NOT contain WORD
  local out; out="$(env -u GITHUB_ACTIONS CI= LC_ALL=C TZ=UTC bash "$SCR" --cards "$2" --index "$2/index.tsv" --ledger "$2/coverage-ledger.tsv" --ratchet "$2/ratchet.tsv" --base-ratchet "$2/ratchet.tsv" --base-ledger "$2/coverage-ledger.tsv" --modules "$mods" --lint "$lint" --today "$TODAY" 2>&1)"
  if grep -qF -- "$3" <<<"$out"; then no "$1: output has '$3'"; else good; fi
}
cases() {
  tree s1 '# max-single-source: 2'
  run at-ratchet-passes 0 "single-source: 2 (ratchet max-single-source 2)" "$tmp/s1"
  nolines at-ratchet-no-hint "$tmp/s1" "single-source cards fell"
  tree s2 '# max-single-source: 1'
  run one-over-fails 1 "FAIL 2 cards cite exactly one distinct source, over ratchet max-single-source 1" "$tmp/s2"
  tree s3 '# max-single-source: 3'
  run one-under-passes-with-hint 0 "NOTE single-source cards fell to 2: lower max-single-source in ratchet.tsv to lock the gain" "$tmp/s3"
  # a second distinct source on a card takes it out of the count
  tree s4 '# max-single-source: 2'
  sed -i.b 's/^- Give every key.*/& [cite: ddia2:ch09]/' "$tmp/s4/cache-aside-invalidation.md"; rm -f "$tmp"/s4/*.b
  run second-source-leaves-the-count 0 "single-source: 1 (ratchet max-single-source 2)|||lower max-single-source" "$tmp/s4"
  tree s5 '# max-single-source: 1'
  sed -i.b 's/^- Give every key.*/& [cite: ddia2:ch09]/' "$tmp/s5/cache-aside-invalidation.md"; rm -f "$tmp"/s5/*.b
  run second-source-at-lower-ratchet 0 "single-source: 1 (ratchet max-single-source 1)" "$tmp/s5"
  # a raise against the base needs a raise line, like every max-*
  tree s6 '# max-single-source: 5'; printf '# max-single-source: 2\n' > "$tmp/s6base.tsv"
  run raise-needs-a-line 1 "max-single-source rose 2->5 on the base ref with no '# raise: max-single-source 2->5 <reason>' line" "$tmp/s6" --base-ratchet "$tmp/s6base.tsv"
  # no key: the check is off (trees that predate the pin), nothing printed
  tree s7
  nolines no-key-no-check "$tmp/s7" "single-source:"
  # the repo's own ratchet carries the pin
  if grep -qE '^# max-single-source: [0-9]+$' "$here/prod-architect/cards/ratchet.tsv"; then good; else no "repo ratchet.tsv has no '# max-single-source: N' line"; fi
}
cases
mutant() { # NAME SED-EXPR CASE-NAME-LABEL: apply to a copy of the script, assert it changed, rerun the cases, they must go RED
  local name="$1" expr="$2" ok_save=$ok before=$bad
  cp "$script" "$tmp/mut.sh"; sed -i.b "$expr" "$tmp/mut.sh"; rm -f "$tmp/mut.sh.b"
  if cmp -s "$script" "$tmp/mut.sh"; then no "mutant $name: expression did not apply"; return; fi
  SCR="$tmp/mut.sh"; QUIET=1; cases; SCR="$script"
  local caught=$bad; bad=$before; QUIET=0
  if [ "$caught" -gt "$before" ]; then ok=$((ok_save + 1)); else ok=$ok_save; no "mutant $name survived (every case stayed green)"; fi
}
mutant check-disabled 's/if len(single_cards) > max_single:/if False:/'
mutant count-never-counts 's/if len(card_srcs) == 1:/if len(card_srcs) == 99:/'
mutant hint-dropped 's/elif len(single_cards) < max_single:/elif False:/'
mutant key-ignored 's/max_single = rvals.get("max-single-source")/max_single = None/'
if [ "$bad" -ne 0 ]; then echo "$bad failed"; exit 1; fi
echo "$ok ok"
