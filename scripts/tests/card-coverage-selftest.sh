#!/usr/bin/env bash
# card-coverage-selftest.sh -- scripts/card-coverage.sh over hermetic fixture trees (the card-lint fixtures + a 4-module tree),
# one RED case per rule, then one mutation of the script per rule (asserted applied; the targeted case must go RED).
# Optional $1 = another copy of card-coverage.sh. Final line: "<N> ok" (exit 0), else "<M> failed" and exit 1.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
script="${1:-$here/scripts/card-coverage.sh}"
lint="$here/scripts/card-lint.py"
fx="$here/scripts/tests/fixtures/card-lint"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
TODAY=2026-12-06; EXP=2027-02-01
T=$'\t'
good() { ok=$((ok + 1)); }
QUIET=0
no() { bad=$((bad + 1)); [ "$QUIET" = 1 ] || echo "FAIL: $1"; }
mods="$tmp/modules"
for m in db-postgres cache-memcached cache-redis orphan-mod; do mkdir -p "$mods/$m"; printf '{"id": "%s"}\n' "$m" > "$mods/$m/module.json"; done
# tree NAME: cards dir with two live cards, index with their two rows + one ddia chapter row nobody cites, ledger for orphan/ch09
tree() {
  local d="$tmp/$1"; rm -rf "$d"; mkdir -p "$d"; cp "$fx"/ok/*.md "$d"/
  printf '# max-filler: 0\n# max-thin: 2\n# max-header-unbacked: 0\n' > "$d/ratchet.tsv"
  cp "$fx/index.tsv" "$d/index.tsv"; printf 'ddia2:ch09%sConsistency\n' "$T" >> "$d/index.tsv"
  { echo "# max-rows: 2"
    printf 'source%sddia2:ch09%smselser%sno card yet%s%s\n' "$T" "$T" "$T" "$T" "$EXP"
    printf 'module%sorphan-mod%smselser%sno card names it yet%s%s\n' "$T" "$T" "$T" "$T" "$EXP"; } > "$d/coverage-ledger.tsv"
}
# run NAME WANT-RC WANT-TEXT DIR [extra args]
SCR="$script"; LINT="$lint"
run() {
  local name="$1" rc="$2" want="$3" d="$4" out got; shift 4
  out="$(env -u GITHUB_ACTIONS CI="${CASE_CI:-}" LC_ALL=C TZ=UTC bash "$SCR" --cards "$d" --index "$d/index.tsv" --ledger "$d/coverage-ledger.tsv" --ratchet "$d/ratchet.tsv" --modules "$mods" --lint "$LINT" --today "$TODAY" "$@" 2>&1)"; got=$?
  case "$out" in *"IndexError: list index out of range"*) CRASHED=2 ;; *Traceback*) CRASHED=1 ;; esac
  local w okw=1; while IFS= read -r w; do grep -qF -- "$w" <<<"$out" || okw=0; done <<<"${want//|||/$'\n'}"
  if [ "$got" = "$rc" ] && [ "$okw" = 1 ]; then good; else no "$name: rc=$got (want $rc) want '$want' got: $(tr '\n' '|' <<<"$out" | cut -c1-900)"; fi
}
ledger() { printf '%s\n' "$2" > "$tmp/$1/coverage-ledger.tsv"; }
row() { printf '%s%s%s%s%s%s%s%s%s\n' "$1" "$T" "$2" "$T" "${3:-mselser}" "$T" "${4:-some reason}" "$T" "${5:-$EXP}"; }
# doctree NAME [AUTH-CARD]: tree + a doc: row (vendor documentation) authoritative for AUTH-CARD (default replication-lag-reads), which cites it
doctree() {
  local d="$tmp/$1" a="${2:-replication-lag-reads}"; tree "$1"
  printf 'doc:fx-doc%sFixture manual%sFixture Inc%sv1%shttps://docs.example.com/fx%s2026-12-01%sSection 4.2 replica lag%s%s%s10 seconds\n' "$T" "$T" "$T" "$T" "$T" "$T" "$T" "$a" "$T" >> "$d/index.tsv"
  sed -i.b '/^Reversal trigger:/s/$/ [cite: doc:fx-doc §Section 4.2]/' "$d/replication-lag-reads.md"; rm -f "$d"/*.b
}
# benchtree NAME [AUTH-CARD]: tree + a bench: row (a measurement of ours) authoritative for AUTH-CARD, which cites it; paths resolve under $tmp/broot
mkdir -p "$tmp/broot/bench"; printf '# h\n' > "$tmp/broot/bench/run.py"; printf 'gain = 0.5\n' > "$tmp/broot/bench/res.txt"; export CARD_LINT_ROOT="$tmp/broot"
benchtree() {
  local d="$tmp/$1" a="${2:-replication-lag-reads}"; tree "$1"
  printf 'bench:fx-bench%sFixture replay%sbench/run.py%sbench/res.txt%s7%sgain%ssynthetic trace, hit ratio only, never latency%s%s%s0.5\n' "$T" "$T" "$T" "$T" "$T" "$T" "$T" "$a" "$T" >> "$d/index.tsv"
  sed -i.b '/^Reversal trigger:/s/$/ [cite: bench:fx-bench]/' "$d/replication-lag-reads.md"; rm -f "$d"/*.b
}
SUMMARY="3 sources, 2 covered, 1 ledgered; 4 modules, 3 covered, 1 ledgered"
cases() {  # the whole battery against $SCR
  tree c; run control 0 "$SUMMARY" "$tmp/c"
  tree s1; : > /dev/null
  # (1) index row without a card
  sed -i.b '/ddia2:ch09/d' "$tmp/s1/coverage-ledger.tsv"; sed -i.b 's/max-rows: 2/max-rows: 1/' "$tmp/s1/coverage-ledger.tsv"; rm -f "$tmp"/s1/*.b
  run src-row-without-card 1 "UNCOVERED source ddia2:ch09" "$tmp/s1"
  # a DDIA chapter row without a card, plus a paper row without a card
  tree s2; printf 'paper:unread%sUnread\n' "$T" >> "$tmp/s2/index.tsv"
  run paper-row-without-card 1 "UNCOVERED source paper:unread" "$tmp/s2"
  # (2) module used by zero cards
  tree m1; { echo "# max-rows: 1"; row source ddia2:ch09; } > "$tmp/m1/coverage-ledger.tsv"
  run module-without-card 1 "UNCOVERED module orphan-mod" "$tmp/m1"
  # (2b) a module a card only NAMES in Alternatives is not a tool of any decision: still uncovered; the same module in the header tools is
  tree al; printf '%s\n' '- Spare engine, built with orphan-mod.' >> "$tmp/al/replication-lag-reads.md"; { echo "# max-rows: 1"; row source ddia2:ch09; } > "$tmp/al/coverage-ledger.tsv"
  run alternatives-mention-is-not-a-tool 1 "UNCOVERED module orphan-mod" "$tmp/al"
  tree al2; sed -i.b 's/^tools: .*/&, orphan-mod/' "$tmp/al2/replication-lag-reads.md"; rm -f "$tmp"/al2/*.b; { echo "# max-rows: 1"; row source ddia2:ch09; } > "$tmp/al2/coverage-ledger.tsv"
  run header-tool-covers-module 0 "4 modules, 4 covered, 0 ledgered" "$tmp/al2"
  # one ledger, many defects (one run): expired, >90 days, owner, duplicate, pin, unknown, malformed
  tree e1; { echo "# max-rows: 1"; row source ddia2:ch09 mselser x 2026-12-05; row module orphan-mod mselser x 2027-03-07; row module db-postgres unassigned
    row module orphan-mod; row module ghost-mod; printf 'source%sddia2:ch10\n' "$T"; } > "$tmp/e1/coverage-ledger.tsv"
  run bad-ledger 1 "expired 2026-12-05|||more than 90 days|||is not a name|||duplicate row|||has 6 rows but pins max-rows 1|||unknown module ghost-mod|||need kind, item, owner, reason, expiry" "$tmp/e1"
  tree p2; sed -i.b '/max-rows/d' "$tmp/p2/coverage-ledger.tsv"; rm -f "$tmp"/p2/*.b
  run ledger-without-pin 1 "no '# max-rows: N' pin" "$tmp/p2"
  tree st; { echo "# max-rows: 3"; row source ddia2:ch09; row module orphan-mod; row module cache-redis; } > "$tmp/st/coverage-ledger.tsv"
  run stale-row 1 "stale ledger row: module cache-redis" "$tmp/st"
  tree un; { echo "# max-rows: 3"; row source ddia2:ch09; row module orphan-mod; row module ghost-mod; } > "$tmp/un/coverage-ledger.tsv"
  run unknown-row 1 "unknown module ghost-mod" "$tmp/un"
  tree bd; { echo "# max-rows: 2"; printf 'source%sddia2:ch09\n' "$T"; row module orphan-mod; } > "$tmp/bd/coverage-ledger.tsv"
  run malformed-row 1 "need kind, item, owner, reason, expiry" "$tmp/bd"
  # (4) superseded card is not coverage: the cache card is superseded by the other one, so paper + two modules lose coverage
  tree sp; sed -i.b 's/^related: .*/&\nsuperseded_by: replication-lag-reads/' "$tmp/sp/cache-aside-invalidation.md"; rm -f "$tmp"/sp/*.b
  run superseded-not-coverage 1 "UNCOVERED source paper:memcache-at-scale" "$tmp/sp"
  run superseded-module-not-coverage 1 "UNCOVERED module cache-memcached" "$tmp/sp"
  # (3) a card whose cite does not resolve: the lint fails, so does the gate
  tree lf; sed -i.b 's/^cite: .*/cite: paper:not-in-index/' "$tmp/lf/cache-aside-invalidation.md"; rm -f "$tmp"/lf/*.b
  run lint-failure-delegated 1 "card-lint failed" "$tmp/lf"
  # no index: RED unless --allow-empty
  tree ni; rm "$tmp/ni/index.tsv"
  run no-index 2 "no index at" "$tmp/ni" --lint "$lint"
  tree ne; rm "$tmp/ne/index.tsv"; rm "$tmp"/ne/*.md; ledger ne "$(echo '# max-rows: 4'; for m in db-postgres cache-memcached cache-redis orphan-mod; do row module $m; done)"
  run allow-empty-no-cards 0 "0 sources, 0 covered, 0 ledgered; 4 modules, 0 covered, 4 ledgered" "$tmp/ne" --allow-empty
  run no-cards-without-allow-empty 2 "FAIL" "$tmp/ne"
  # index present but empty / comments only: RED even with --allow-empty
  tree ie; printf '# nothing yet\n\n' > "$tmp/ie/index.tsv"
  run empty-index-allow-empty 2 "has no data rows" "$tmp/ie" --allow-empty
  # owner shape, CRLF in the ledger
  tree ow; { echo "# max-rows: 2"; row source ddia2:ch09 Mati; row module orphan-mod mselser; } > "$tmp/ow/coverage-ledger.tsv"
  run owner-shape 1 "is not a name" "$tmp/ow"
  tree cr; awk '{printf "%s\r\n", $0}' "$tmp/cr/coverage-ledger.tsv" > "$tmp/cr/x" && mv "$tmp/cr/x" "$tmp/cr/coverage-ledger.tsv"
  run crlf-ledger 1 "CR in line" "$tmp/cr"
  # module tree defects, read by the lint's own function
  mkdir -p "$tmp/bm"; cp -R "$mods"/. "$tmp/bm"/; mkdir -p "$tmp/bm/nojson"; mkdir -p "$tmp/bm/other"; printf '{"id": "db-postgres"}\n' > "$tmp/bm/other/module.json"
  tree bmt; run module-tree-defects 1 "module dir without module.json|||differs from its dir name|||duplicate module id db-postgres" "$tmp/bmt" --modules "$tmp/bm"
  # commented-out cite and commented-out Alternatives bullet are not coverage
  tree hc; sed -i.b 's/^- Delete the cached key.*/& <!-- [cite: ddia2:ch09] -->/' "$tmp/hc/cache-aside-invalidation.md"; sed -i.b '/^## Avoid/i\
<!-- - Pin reads. [cite: ddia2:ch09] -->\
<!--\
- Multi-line [cite: ddia2:ch09] built with orphan-mod\
-->' "$tmp/hc/cache-aside-invalidation.md"; printf '<!-- - Extra, built with orphan-mod. -->\n' >> "$tmp/hc/replication-lag-reads.md"; rm -f "$tmp"/hc/*.b
  echo "# max-rows: 0" > "$tmp/hc/coverage-ledger.tsv"
  run html-comment-not-coverage 1 "UNCOVERED source ddia2:ch09|||UNCOVERED module orphan-mod" "$tmp/hc"
  # (1b) coverage is DISTINCT CARDS (or a backed header), never a count of bullets in one card
  noch09() { { echo "# max-rows: 1"; row module orphan-mod; } > "$tmp/$1/coverage-ledger.tsv"; }
  C=cache-aside-invalidation.md; R=replication-lag-reads.md
  tree k1b; sed -i.b 's/^- Give every key.*/& [cite: ddia2:ch09]/' "$tmp/k1b/$C"; rm -f "$tmp"/k1b/*.b
  run one-bullet-leaves-ledger-row 0 "3 sources, 2 covered, 1 ledgered" "$tmp/k1b"
  tree k1c; sed -i.b 's/^- Give every key.*/& [cite: ddia2:ch09]/;s/^- Throttle refills.*/& [cite: ddia2:ch09]/;s/^- Delete the cached key.*/& [cite: ddia2:ch09]/' "$tmp/k1c/$C"; rm -f "$tmp"/k1c/*.b; noch09 k1c
  run three-bullets-in-one-card-uncovered 1 "UNCOVERED source ddia2:ch09" "$tmp/k1c"
  tree k1d; sed -i.b 's/^- Give every key.*/& [cite: ddia2:ch09] [cite: ddia2:ch09]/' "$tmp/k1d/$C"; sed -i.b 's/^- Give every key.*/&/' "$tmp/k1d/$C"; rm -f "$tmp"/k1d/*.b; noch09 k1d
  grep '^- Give every key' "$tmp/k1d/$C" >> "$tmp/k1d/dup.txt"; sed -i.b "/^- Give every key/r $tmp/k1d/dup.txt" "$tmp/k1d/$C"; rm -f "$tmp"/k1d/*.b "$tmp/k1d/dup.txt"
  run duplicate-bullet-and-tags-in-one-card-uncovered 1 "UNCOVERED source ddia2:ch09" "$tmp/k1d"
  tree k2; sed -i.b 's/^- Give every key.*/& [cite: ddia2:ch09]/' "$tmp/k2/$C"; sed -i.b 's/^- Cap follower.*/& [cite: ddia2:ch09]/' "$tmp/k2/$R"; rm -f "$tmp"/k2/*.b; noch09 k2
  printf '# max-filler: 0\n# max-thin: 3\n# max-header-unbacked: 0\n' > "$tmp/k2/ratchet.tsv"
  run two-cards-cover-and-are-thin 0 "THIN ddia2:ch09: header=- backed=- bullet-cards=2 in cache-aside-invalidation:1,replication-lag-reads:1|||thin: 3 (ratchet max-thin 3)|||3 sources, 3 covered, 0 ledgered" "$tmp/k2"
  run report-lists-every-source 0 "SOURCE ddia2:ch09 THIN header=- backed=- bullet-cards=2|||SOURCE ddia2:ch05 THIN header=replication-lag-reads backed=replication-lag-reads" "$tmp/k2" --report
  printf '# max-filler: 0\n# max-thin: 2\n# max-header-unbacked: 0\n' > "$tmp/k2/ratchet.tsv"
  run thin-ratchet-rise 1 "3 thin sources exceed ratchet max-thin 2" "$tmp/k2"
  printf '# max-filler: 0\n' > "$tmp/k2/ratchet.tsv"
  run thin-ratchet-missing-pin 1 "no '# max-thin: N' in ratchet file" "$tmp/k2"
  # struck-through, quoted and Alternatives text never covers (each card cites ch09 only there)
  tree k4; sed -i.b 's/^- Give every key.*/& ~~[cite: ddia2:ch09]~~/' "$tmp/k4/$C"; sed -i.b 's/^- Cap follower.*/& `[cite: ddia2:ch09]`/' "$tmp/k4/$R"; rm -f "$tmp"/k4/*.b; noch09 k4
  run struck-and-quoted-cites-never-cover 1 "UNCOVERED source ddia2:ch09" "$tmp/k4"
  tree k5; sed -i.b 's/^- Write-through caching.*/& [cite: ddia2:ch09]/' "$tmp/k5/$C"; sed -i.b 's/^- Synchronous replication.*/& [cite: ddia2:ch09]/' "$tmp/k5/$R"; rm -f "$tmp"/k5/*.b; noch09 k5
  run alternatives-bullets-never-cover 1 "UNCOVERED source ddia2:ch09" "$tmp/k5"
  # the header cite is tied to a bullet of the same card: a header swapped to an unrelated source covers nothing
  tree k3; sed -i.b 's/^cite: .*/cite: ddia2:ch09/;s/^related: .*/&\nedition: 2e/' "$tmp/k3/$C"; rm -f "$tmp"/k3/*.b
  { echo "# max-rows: 3"; row module orphan-mod; row source paper:memcache-at-scale; row source ddia2:ch09; } > "$tmp/k3/coverage-ledger.tsv"
  printf '# max-filler: 0\n# max-thin: 2\n# max-header-unbacked: 1\n' > "$tmp/k3/ratchet.tsv"
  run header-swap-covers-nothing 0 "3 sources, 1 covered, 2 ledgered" "$tmp/k3"
  noch09 k3; printf '# max-filler: 0\n# max-thin: 2\n# max-header-unbacked: 1\n' > "$tmp/k3/ratchet.tsv"
  run header-swap-uncovered 1 "UNCOVERED source ddia2:ch09 (needs a header cite its own card backs" "$tmp/k3"
  tree k6; sed -i.b 's/^cite: .*/cite: ddia2:ch09/;s/^related: .*/&\nedition: 2e/;s/^- Give every key.*/& [cite: ddia2:ch09]/' "$tmp/k6/$C"; rm -f "$tmp"/k6/*.b
  { echo "# max-rows: 2"; row module orphan-mod; row source paper:memcache-at-scale; } > "$tmp/k6/coverage-ledger.tsv"
  run backed-header-covers 0 "THIN ddia2:ch09: header=cache-aside-invalidation backed=cache-aside-invalidation bullet-cards=1" "$tmp/k6"
  # ratchets may not rise past the base ref without a raise line; duplicate keys; base unreadable in CI
  tree b1; printf '# max-thin: 1\n' > "$tmp/bf-b1-base-ratchet.tsv"
  run base-rise-without-raise 1 "max-thin rose 1->2 on the base ref with no '# raise: max-thin 1->2 <reason>' line" "$tmp/b1" --base-ratchet "$tmp/bf-b1-base-ratchet.tsv"
  printf '# raise: max-thin 1->2 the new rule needs two sources to stay thin until a second card lands\n' >> "$tmp/b1/ratchet.tsv"
  run base-rise-with-raise 0 "RAISE ratchet.tsv max-thin 1->2: the new rule needs two sources" "$tmp/b1" --base-ratchet "$tmp/bf-b1-base-ratchet.tsv"
  printf '# raise: max-thin 1->2 ok\n' > "$tmp/b1/ratchet.tsv"; printf '# max-thin: 2\n' >> "$tmp/b1/ratchet.tsv"
  run raise-line-needs-a-reason 1 "a raise line is" "$tmp/b1" --base-ratchet "$tmp/bf-b1-base-ratchet.tsv"
  tree b2; printf '# max-rows: 0\n' > "$tmp/bf-b2-base-ledger.tsv"
  run ledger-rise-without-raise 1 "max-rows rose 0->2 on the base ref with no '# raise: max-rows 0->2" "$tmp/b2" --base-ledger "$tmp/bf-b2-base-ledger.tsv"
  tree b3; printf '# max-thin: 2\n# max-thin: 1\n' > "$tmp/b3/ratchet.tsv"
  run ratchet-duplicate-key 1 "duplicate key max-thin" "$tmp/b3"
  tree b4; printf '# max-thin: 5\n' > "$tmp/bf-b4-base-ratchet.tsv"
  run base-fall-is-noted 0 "NOTE ratchet.tsv: max-thin fell 5->2 (good)" "$tmp/b4" --base-ratchet "$tmp/bf-b4-base-ratchet.tsv"
  # real git base: a throwaway repo; --base missing is a NOTE outside CI and a FAIL in CI (fail closed)
  tree g1; gr="$tmp/gr-g1"; mkdir -p "$gr"; printf '# max-thin: 1\n' > "$gr/ratchet.tsv"
  git -C "$gr" init -q 2>/dev/null; git -C "$gr" add ratchet.tsv; git -C "$gr" -c user.name=t -c user.email=t@t commit -qm base 2>/dev/null; cp "$tmp/g1/ratchet.tsv" "$gr/ratchet.tsv"
  base="$(git -C "$gr" rev-parse HEAD)"
  run git-base-rise 1 "max-thin rose 1->2 on the base ref" "$tmp/g1" --ratchet "$gr/ratchet.tsv" --repo "$gr" --base "$base"
  CASE_CI=true run git-base-unreadable-in-ci 1 "cannot read base ref nope in CI" "$tmp/g1" --ratchet "$gr/ratchet.tsv" --repo "$gr" --base nope
  run git-base-unreadable-outside-ci 0 "NOTE base comparison skipped: no ref nope" "$tmp/g1" --ratchet "$gr/ratchet.tsv" --repo "$gr" --base nope
  # a raise line is valid only when NEW in this change and exactly base -> current: parked, stale and mismatched lines are errors
  tree p1; printf '# max-thin: 2\n# raise: max-thin 2->9 parked for a later change nobody will review then\n' > "$tmp/p1/ratchet.tsv"; printf '# max-thin: 2\n' > "$tmp/bf-p1.tsv"
  run parked-raise-value-unchanged 1 "stale raise line '# raise: max-thin 2->9 ...' matches no change (base 2, current 2): delete that line" "$tmp/p1" --base-ratchet "$tmp/bf-p1.tsv"
  # a raise line already on the base authorises nothing and is not an error (master stays green after the merge)
  printf '# max-thin: 9\n# raise: max-thin 2->9 parked for a later change nobody will review then\n' > "$tmp/bf-p2.tsv"
  tree p2; cp "$tmp/bf-p2.tsv" "$tmp/p2/ratchet.tsv"
  run raise-line-already-on-base 0 "NOTE ratchet.tsv: raise line 'max-thin 2->9' already on base, no longer needed: delete at leisure" "$tmp/p2" --base-ratchet "$tmp/bf-p2.tsv"
  printf '# max-thin: 2\n# raise: max-thin 2->9 parked for a later change nobody will review then\n' > "$tmp/bf-p2b.tsv"
  tree p2b; printf '# max-thin: 9\n# raise: max-thin 2->9 parked for a later change nobody will review then\n' > "$tmp/p2b/ratchet.tsv"
  run base-line-does-not-authorise-a-rise 1 "max-thin rose 2->9 on the base ref with no '# raise: max-thin 2->9 <reason>' line" "$tmp/p2b" --base-ratchet "$tmp/bf-p2b.tsv"
  tree p2c; printf '# max-thin: 9\n# raise: max-thin 2->9 parked for a later change nobody will review then\n# max-thin: 9\n' > /dev/null
  printf '# max-thin: 12\n# raise: max-thin 2->9 parked for a later change nobody will review then\n# raise: max-thin 9->12 a new correct line for this change only\n' > "$tmp/p2c/ratchet.tsv"
  printf '# max-thin: 9\n# raise: max-thin 2->9 parked for a later change nobody will review then\n' > "$tmp/bf-p2c.tsv"
  run base-line-plus-new-correct-line 0 "RAISE ratchet.tsv max-thin 9->12: a new correct line for this change only" "$tmp/p2c" --base-ratchet "$tmp/bf-p2c.tsv"
  tree p2d; printf '# max-thin: 2\n# raise: max-thin 2->9 reworded reason for the same parked numbers here\n' > "$tmp/p2d/ratchet.tsv"
  run reworded-parked-line-is-new-and-stale 1 "stale raise line '# raise: max-thin 2->9 ...' matches no change (base 2, current 2)" "$tmp/p2d" --base-ratchet "$tmp/bf-p2b.tsv"
  tree p2e; printf '# max-thin: 12\n# raise: max-thin 2->12 first copy of the new line\n# raise: max-thin 2->12 second copy of the new line\n' > "$tmp/p2e/ratchet.tsv"; printf '# max-thin: 2\n' > "$tmp/bf-p2e.tsv"
  run duplicate-new-raise-line 1 "duplicate new raise line '# raise: max-thin 2->12 ...'" "$tmp/p2e" --base-ratchet "$tmp/bf-p2e.tsv"
  tree p3; printf '# max-thin: 9\n# raise: max-thin 1->9 wrong old value in this raise line\n' > "$tmp/p3/ratchet.tsv"; printf '# max-thin: 2\n' > "$tmp/bf-p3.tsv"
  run raise-line-wrong-old 1 "stale raise line '# raise: max-thin 1->9 ...' matches no change (base 2, current 9)" "$tmp/p3" --base-ratchet "$tmp/bf-p3.tsv"
  tree p4; printf '# max-thin: 9\n# raise: max-thin 2->7 wrong new value in this raise line\n' > "$tmp/p4/ratchet.tsv"
  run raise-line-wrong-new 1 "stale raise line '# raise: max-thin 2->7 ...' matches no change (base 2, current 9)|||rose 2->9 on the base ref with no" "$tmp/p4" --base-ratchet "$tmp/bf-p3.tsv"
  # bench: sources behave like doc: sources (ONE live authoritative card covers, never THIN), and the lint ties row and card
  benchtree bc; run bench-covered-by-one-authoritative-card 0 "4 sources, 3 covered, 1 ledgered|||SOURCE bench:fx-bench covered" "$tmp/bc" --report
  benchtree bs; sed -i.b 's/^related: .*/&\nsuperseded_by: cache-aside-invalidation/' "$tmp/bs/replication-lag-reads.md"; rm -f "$tmp"/bs/*.b
  run bench-superseded-card-not-coverage 1 "UNCOVERED source bench:fx-bench" "$tmp/bs"
  benchtree bw cache-aside-invalidation
  run bench-cited-by-card-not-listed 1 "card-lint failed" "$tmp/bw"
  benchtree bf; sed -i.b "s/${T}0\.5\$/${T}0.6/" "$tmp/bf/index.tsv"; rm -f "$tmp"/bf/*.b
  run bench-figure-not-in-results 1 "card-lint failed" "$tmp/bf"
  benchtree be; printf '# outside the root\\n' > "$tmp/run.py"; sed -i.b 's#bench/run.py#../run.py#' "$tmp/be/index.tsv"; rm -f "$tmp"/be/*.b
  run bench-path-escapes-root 1 "card-lint failed" "$tmp/be"
  # a card copied under a new id covers nothing: an identical bullet counts once across the whole library
  tree d1; sed 's/^id: .*/id: copy-of-cache/' "$tmp/d1/$C" > "$tmp/d1/copy-of-cache.md"; sed -i.b 's/^- Give every key.*/& [cite: ddia2:ch09]/' "$tmp/d1/$C" "$tmp/d1/copy-of-cache.md"; rm -f "$tmp"/d1/*.b; noch09 d1
  # doc: sources (vendor documentation): ONE live card named authoritative covers; never THIN; a superseded card does not; the lint ties row and card
  doctree dc; run doc-covered-by-one-authoritative-card 0 "4 sources, 3 covered, 1 ledgered|||SOURCE doc:fx-doc covered" "$tmp/dc" --report
  doctree ds; sed -i.b 's/^related: .*/&\nsuperseded_by: cache-aside-invalidation/' "$tmp/ds/replication-lag-reads.md"; rm -f "$tmp"/ds/*.b
  run doc-superseded-card-not-coverage 1 "UNCOVERED source doc:fx-doc (a doc: row needs a live card in its authoritative_for column" "$tmp/ds"
  doctree dn; sed -i.b 's/ \[cite: doc:fx-doc §Section 4.2\]//' "$tmp/dn/replication-lag-reads.md"; rm -f "$tmp"/dn/*.b
  run doc-row-not-cited-by-its-card 1 "card-lint failed" "$tmp/dn"
  doctree dw cache-aside-invalidation
  run doc-cited-by-card-not-listed 1 "card-lint failed" "$tmp/dw"
  run copied-card-covers-nothing 1 "UNCOVERED source ddia2:ch09" "$tmp/d1"
  tree nm; run no-modules 2 "no modules under" "$tmp/nm" --modules "$tmp/nowhere"
}
cases
# --- mutants: copy the script, break ONE rule, the targeted case must go RED (and the sed must have applied)
mutant() {  # NAME SED-EXPR CASE-NAME [lint]
  local name="$1" expr="$2" target="$3" cp="$tmp/mut-$1.sh"
  local src="$script"; [ "${4:-}" = lint ] && src="$lint" && cp="$tmp/mut-$1.py"
  sed "$expr" "$src" > "$cp"
  if cmp -s "$cp" "$src"; then no "mutant $name: not applied"; return; fi
  if [ "${4:-}" = lint ]; then python3 -I -c 'import sys;compile(open(sys.argv[1]).read(),sys.argv[1],"exec")' "$cp" >/dev/null 2>&1; pg=$?; else { bash -n "$cp" && sed -n '/^exec python3 .*<<.PY.$/,/^PY$/p' "$cp" | sed '1d;$d' | python3 -I -c 'import sys;compile(sys.stdin.read(),"m","exec")'; } >/dev/null 2>&1; pg=$?; fi
  if [ "$pg" -ne 0 ]; then no "mutant $name: does not parse (a syntax error is not a caught mutant)"; return; fi; CRASHED=0
  local before=$bad; SCR="$script"; [ "${4:-}" = lint ] && LINT="$cp" || SCR="$cp"; bad=0; ok_save=$ok; QUIET=1
  case "$target" in
    src) tree m_s; sed -i.b '/ddia2:ch09/d;s/max-rows: 2/max-rows: 1/' "$tmp/m_s/coverage-ledger.tsv"; rm -f "$tmp"/m_s/*.b; run x 1 "UNCOVERED source ddia2:ch09" "$tmp/m_s" ;;
    mod) tree m_m; { echo "# max-rows: 1"; row source ddia2:ch09; } > "$tmp/m_m/coverage-ledger.tsv"; run x 1 "UNCOVERED module orphan-mod" "$tmp/m_m" ;;
    altmod) tree m_a; printf '%s\n' '- Spare engine, built with orphan-mod.' >> "$tmp/m_a/replication-lag-reads.md"; { echo "# max-rows: 1"; row source ddia2:ch09; } > "$tmp/m_a/coverage-ledger.tsv"; run x 1 "UNCOVERED module orphan-mod" "$tmp/m_a" ;;
    exp) tree m_e; { echo "# max-rows: 2"; row source ddia2:ch09 mselser x 2026-12-05; row module orphan-mod; } > "$tmp/m_e/coverage-ledger.tsv"; run x 1 "expired" "$tmp/m_e" ;;
    stale) tree m_t; { echo "# max-rows: 3"; row source ddia2:ch09; row module orphan-mod; row module cache-redis; } > "$tmp/m_t/coverage-ledger.tsv"; run x 1 "stale ledger row" "$tmp/m_t" ;;
    pin) tree m_p; sed -i.b 's/max-rows: 2/max-rows: 1/' "$tmp/m_p/coverage-ledger.tsv"; rm -f "$tmp"/m_p/*.b; run x 1 "pins max-rows" "$tmp/m_p" ;;
    docsup) doctree m_ds; sed -i.b 's/^related: .*/&\nsuperseded_by: cache-aside-invalidation/' "$tmp/m_ds/replication-lag-reads.md"; rm -f "$tmp"/m_ds/*.b; run x 1 "UNCOVERED source doc:fx-doc" "$tmp/m_ds" ;;
    doclint) doctree m_dl; sed -i.b 's/ \[cite: doc:fx-doc §Section 4.2\]//' "$tmp/m_dl/replication-lag-reads.md"; rm -f "$tmp"/m_dl/*.b; run x 1 "card-lint failed" "$tmp/m_dl" ;;
    benchlint) benchtree m_bl; sed -i.b 's/ \[cite: bench:fx-bench\]//' "$tmp/m_bl/replication-lag-reads.md"; rm -f "$tmp"/m_bl/*.b; run x 1 "card-lint failed" "$tmp/m_bl" ;;
    benchfig) benchtree m_bf; sed -i.b "s/${T}0\.5\$/${T}0.6/" "$tmp/m_bf/index.tsv"; rm -f "$tmp"/m_bf/*.b; run x 1 "card-lint failed" "$tmp/m_bf" ;;
    benchesc) benchtree m_be; printf '# outside the root\\n' > "$tmp/run.py"; sed -i.b 's#bench/run.py#../run.py#' "$tmp/m_be/index.tsv"; rm -f "$tmp"/m_be/*.b; run x 1 "card-lint failed" "$tmp/m_be" ;;
    benchsup) benchtree m_bs; sed -i.b 's/^related: .*/&\nsuperseded_by: cache-aside-invalidation/' "$tmp/m_bs/replication-lag-reads.md"; rm -f "$tmp"/m_bs/*.b; run x 1 "UNCOVERED source bench:fx-bench" "$tmp/m_bs" ;;
    sup) tree m_u; sed -i.b 's/^related: .*/&\nsuperseded_by: replication-lag-reads/' "$tmp/m_u/cache-aside-invalidation.md"; rm -f "$tmp"/m_u/*.b; run x 1 "UNCOVERED source paper:memcache-at-scale" "$tmp/m_u" ;;
    idx) tree m_i; rm "$tmp/m_i/index.tsv"; run x 2 "no index at" "$tmp/m_i" ;;
    emptyidx) tree m_e2; printf '# x\n' > "$tmp/m_e2/index.tsv"; run x 2 "has no data rows" "$tmp/m_e2" --allow-empty ;;
    owner) tree m_o; { echo "# max-rows: 2"; row source ddia2:ch09 Mati; row module orphan-mod mselser; } > "$tmp/m_o/coverage-ledger.tsv"; run x 1 "is not a name" "$tmp/m_o" ;;
    crlf) tree m_c; awk '{printf "%s\r\n", $0}' "$tmp/m_c/coverage-ledger.tsv" > "$tmp/m_c/x" && mv "$tmp/m_c/x" "$tmp/m_c/coverage-ledger.tsv"; run x 1 "CR in line" "$tmp/m_c" ;;
    modtree) mkdir -p "$tmp/m_bm/nojson"; cp -R "$mods"/. "$tmp/m_bm"/; tree m_b; run x 1 "module dir without module.json" "$tmp/m_b" --modules "$tmp/m_bm" ;;
    html) tree m_h; sed -i.b 's/^- Delete the cached key.*/& <!-- [cite: ddia2:ch09] -->/;s/^- Give every key.*/& <!-- [cite: ddia2:ch09] -->/' "$tmp/m_h/cache-aside-invalidation.md"; sed -i.b 's/^- Cap follower.*/& <!-- [cite: ddia2:ch09] -->/' "$tmp/m_h/replication-lag-reads.md"; rm -f "$tmp"/m_h/*.b; echo "# max-rows: 0" > "$tmp/m_h/coverage-ledger.tsv"; run x 1 "UNCOVERED source ddia2:ch09" "$tmp/m_h" ;;
    tab) tree m_tb; sed -i.b 's/^decision: .*/decision: a\tb/' "$tmp/m_tb/cache-aside-invalidation.md"; rm -f "$tmp"/m_tb/*.b; run x 1 "card-lint failed" "$tmp/m_tb" ;;
    nested) tree m_n; mkdir -p "$tmp/m_n/sub"; : > "$tmp/m_n/sub/index.tsv"; run x 1 "card-lint failed" "$tmp/m_n" ;;
    kone) tree m_k; sed -i.b 's/^- Give every key.*/& [cite: ddia2:ch09]/;s/^- Throttle refills.*/& [cite: ddia2:ch09]/' "$tmp/m_k/cache-aside-invalidation.md"; rm -f "$tmp"/m_k/*.b; { echo "# max-rows: 1"; row module orphan-mod; } > "$tmp/m_k/coverage-ledger.tsv"; run x 1 "UNCOVERED source ddia2:ch09" "$tmp/m_k" ;;
    hdr) tree m_hd; sed -i.b 's/^cite: .*/cite: ddia2:ch09/;s/^related: .*/&\nedition: 2e/' "$tmp/m_hd/cache-aside-invalidation.md"; rm -f "$tmp"/m_hd/*.b; { echo "# max-rows: 2"; row module orphan-mod; row source paper:memcache-at-scale; } > "$tmp/m_hd/coverage-ledger.tsv"; printf '# max-filler: 0\n# max-thin: 2\n# max-header-unbacked: 1\n' > "$tmp/m_hd/ratchet.tsv"; run x 1 "UNCOVERED source ddia2:ch09" "$tmp/m_hd" ;;
    thin) tree m_th; printf '# max-thin: 1\n' > "$tmp/m_th/ratchet.tsv"; run x 1 "exceed ratchet max-thin" "$tmp/m_th" ;;
    report) tree m_rp; run x 0 "SOURCE ddia2:ch05 THIN header=replication-lag-reads" "$tmp/m_rp" --report ;;
    baserise) tree m_br; printf '# max-thin: 1\n' > "$tmp/bf-m_br-base.tsv"; run x 1 "rose 1->2" "$tmp/m_br" --base-ratchet "$tmp/bf-m_br-base.tsv" ;;
    dupkey) tree m_dk; printf '# max-thin: 2\n# max-thin: 1\n' > "$tmp/m_dk/ratchet.tsv"; run x 1 "duplicate key" "$tmp/m_dk" ;;
    ciclosed) tree m_ci; gr="$tmp/gr-ci"; mkdir -p "$gr"; printf '# max-thin: 2\n' > "$gr/ratchet.tsv"; git -C "$gr" init -q 2>/dev/null; CASE_CI=true run x 1 "cannot read base ref" "$tmp/m_ci" --ratchet "$gr/ratchet.tsv" --repo "$gr" --base nope ;;
    copy) tree m_cp; sed 's/^id: .*/id: copy-of-cache/' "$tmp/m_cp/cache-aside-invalidation.md" > "$tmp/m_cp/copy-of-cache.md"; sed -i.b 's/^- Give every key.*/& [cite: ddia2:ch09]/' "$tmp/m_cp/cache-aside-invalidation.md" "$tmp/m_cp/copy-of-cache.md"; rm -f "$tmp"/m_cp/*.b; { echo "# max-rows: 1"; row module orphan-mod; } > "$tmp/m_cp/coverage-ledger.tsv"; run x 1 "UNCOVERED source ddia2:ch09" "$tmp/m_cp" ;;
    parked) tree m_pk; printf '# max-thin: 2\n# raise: max-thin 2->9 parked for a later change nobody will review then\n' > "$tmp/m_pk/ratchet.tsv"; printf '# max-thin: 2\n' > "$tmp/bf-mpk.tsv"; run x 1 "stale raise line" "$tmp/m_pk" --base-ratchet "$tmp/bf-mpk.tsv" ;;
    anyraise) tree m_ar; printf '# max-thin: 9\n# raise: max-thin 1->7 wrong numbers but the key is right here\n' > "$tmp/m_ar/ratchet.tsv"; printf '# max-thin: 2\n' > "$tmp/bf-mar.tsv"; run x 1 "stale raise line" "$tmp/m_ar" --base-ratchet "$tmp/bf-mar.tsv" ;;
    onbase) tree m_ob; printf '# max-thin: 9\n# raise: max-thin 2->9 parked for a later change nobody will review then\n' > "$tmp/m_ob/ratchet.tsv"; printf '# max-thin: 2\n# raise: max-thin 2->9 parked for a later change nobody will review then\n' > "$tmp/bf-mob.tsv"; run x 1 "rose 2->9" "$tmp/m_ob" --base-ratchet "$tmp/bf-mob.tsv" ;;
    struck) tree m_sk; sed -i.b 's/^- Give every key.*/& ~~[cite: ddia2:ch09]~~/' "$tmp/m_sk/cache-aside-invalidation.md"; sed -i.b 's/^- Cap follower.*/& ~~[cite: ddia2:ch09]~~/' "$tmp/m_sk/replication-lag-reads.md"; rm -f "$tmp"/m_sk/*.b; { echo "# max-rows: 1"; row module orphan-mod; } > "$tmp/m_sk/coverage-ledger.tsv"; run x 1 "UNCOVERED source ddia2:ch09" "$tmp/m_sk" ;;
    alt) tree m_al; sed -i.b 's/^- Write-through caching.*/& [cite: ddia2:ch09]/' "$tmp/m_al/cache-aside-invalidation.md"; sed -i.b 's/^- Synchronous replication.*/& [cite: ddia2:ch09]/' "$tmp/m_al/replication-lag-reads.md"; rm -f "$tmp"/m_al/*.b; { echo "# max-rows: 1"; row module orphan-mod; } > "$tmp/m_al/coverage-ledger.tsv"; run x 1 "UNCOVERED source ddia2:ch09" "$tmp/m_al" ;;
    lint) tree m_l; sed -i.b 's/^cite: .*/cite: paper:not-in-index/' "$tmp/m_l/cache-aside-invalidation.md"; rm -f "$tmp"/m_l/*.b; run x 1 "card-lint failed" "$tmp/m_l" ;;
  esac
  if { [ "$name" = base-raise-line-optional ] && [ "${CRASHED:-0}" != 2 ]; } || { [ "$name" != base-raise-line-optional ] && [ "${CRASHED:-0}" != 0 ]; }; then CRASHED=0; SCR="$script"; LINT="$lint"; QUIET=0; bad=$before; ok=$ok_save; no "mutant $name crashed (Traceback) or lost its measured outcome: a crash is not a rule break (only base-raise-line-optional is expected to end in IndexError)"; return; fi
  local caught=$bad; bad=$before; SCR="$script"; LINT="$lint"; QUIET=0
  if [ "$caught" -ne 0 ]; then ok=$((ok_save + 1)); else ok=$ok_save; no "mutant $name survived (case stayed green)"; fi
  [ "$caught" -ne 0 ] && echo "MUTATION-RED: $name"
}
mutant ignore-index-rows 's/if l.strip() and not l.startswith("#"):/if False:/' src
mutant ignore-module-coverage 's/elif (kind, it) in led:/elif True:/' mod
mutant alternatives-name-a-tool 's/live_tools.update(csv(f\[8\]))/live_tools.update(csv(f[3]))/' altmod
mutant ignore-expiry 's/if d < today:/if False:/' exp
mutant ignore-stale 's/if (kind, it) in led:$/if False:/' stale
mutant ignore-pin 's/elif pin != rows:/elif False:/' pin
mutant count-superseded 's/            if f\[4\]:/            if False:/' sup
mutant index-optional 's/elif not have_index and not allow_empty:$/elif False:/' idx
mutant empty-index-ok 's/^if have_index and not src:/if False:/' emptyidx
mutant owner-any 's/if not re.fullmatch(r"\[a-z\]\[a-z0-9-\]{2,}", owner) or /if /;s/owner in ("tbd".*"unassigned"):/False:/' owner
mutant crlf-ok 's/if "\\r" in l:/if False:/' crlf
mutant html-comment-covers 's/^    body = re.sub(r"<!--.*$/    pass/' html lint
mutant module-tree-lax 's/module dir without module.json/ok/;s/^            findings.append("%s: ok" % os.path.join(root, d))/            pass/' modtree lint
mutant tab-in-header-ok 's/elif "\\t" in v:/elif False:/' tab lint
mutant nested-index-ok 's/ and (f == "SCHEMA.md" or root == top)//' nested lint
mutant one-card-covers 's/^K = 2 /K = 1 /' kone
mutant header-without-bullet-covers 's/^def backed(s): return .*/def backed(s): return hdr_cards.get(s, [])/' hdr
mutant thin-ratchet-ignored 's/    if len(thins) > max_thin:/    if False:/' thin
mutant report-ignored 's/^if report:/if False:/' report
mutant base-rise-allowed 's/        if v > base\[k\]:/        if False:/' baserise
mutant base-raise-line-optional 's/            if ok:/            if True:/' baserise
mutant duplicate-key-allowed 's/            elif k in vals:/            elif False:/' dupkey lint
mutant ci-open-when-base-unreadable 's/        if os.environ.get("CI") == "true":/        if False:/' ciclosed
mutant copied-bullets-count-per-card 's/                if h in seen_bullets:/                if False:/' copy
mutant raise-line-parked-accepted 's/ and cur\[k\] == new and base\[k\] == old and new > old:/ and base[k] == old and new > old:/' parked
mutant raise-line-any-numbers 's/        if k in cur and k in base and cur\[k\] == new and base\[k\] == old and new > old:/        if k in cur:/' anyraise
mutant raise-line-on-base-accepted 's/        if r in braises:/        if r in braises and False:/' onbase
mutant struck-text-covers 's/~~\.\*?~~|//' struck lint
mutant alternatives-count 's/for s in ("Choose", "Avoid", "Failure modes"):/for s in ("Choose", "Avoid", "Failure modes", "Alternatives"):/' alt lint
mutant doc-covered-by-nothing 's/^def covered(s): return bool(doc_live(s)) if s.startswith(("doc:", "bench:")) else/def covered(s): return True if s.startswith(("doc:", "bench:")) else/' docsup
mutant doc-row-cite-unchecked 's/^        if a in cites and did not in cites\[a\]:/        if False:/' doclint lint
mutant bench-row-cite-unchecked 's/^        if a in cites and did not in cites\[a\]:/        if False:/' benchlint lint
mutant bench-figure-unchecked 's/            if "%s = %s" % (c\["statistic"\], c\["figure"\]) not in lines:/            if False:/' benchfig lint
mutant bench-root-escape-unchecked 's/            if not BENCH_PATH_RE.match(v) or ".." in v.split("\/"):/            if False:/;s/            elif not os.path.isfile(os.path.join(root, v)) or not os.path.realpath(os.path.join(root, v)).startswith(root + os.sep):/            elif not os.path.isfile(os.path.join(root, v)):/' benchesc lint
mutant bench-covered-by-nothing 's/^def covered(s): return bool(doc_live(s)) if s.startswith(("doc:", "bench:")) else/def covered(s): return True if s.startswith(("doc:", "bench:")) else/' benchsup
mutant lint-ignored 's/if r.returncode != 0:/if False:/' lint
if [ "$bad" -ne 0 ]; then echo "$bad failed"; exit 1; fi
echo "$ok ok"
