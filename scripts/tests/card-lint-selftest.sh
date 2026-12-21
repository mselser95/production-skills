#!/usr/bin/env bash
# card-lint-selftest.sh -- scripts/card-lint.py against two good fixture cards and one RED case per rule.
# Hermetic (private temp dir, no network). Optional $1 = another copy of card-lint.py (mutation proofs).
# Final line: "<N> ok" (exit 0), else "<M> failed" and exit 1.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lint="${1:-$here/scripts/card-lint.py}"
fxd="$here/scripts/tests/fixtures/card-lint"
fx="$fxd/ok"; idx="$fxd/index.tsv"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
run() { python3 -I -B "$lint" "$@" 2>&1; }
pass() { echo P > "$tmp/res.$BASHPID.$RANDOM"; }
fail() { echo "F $1" > "$tmp/res.$BASHPID.$RANDOM"; }
a=replication-lag-reads.md; b=cache-aside-invalidation.md

# Cases are queued and run in ONE python process at the end (the interpreter start dominated the run time).
Q="$tmp/queue"; : > "$Q"
enq() { local x; for x in "$@"; do printf '%s\037' "$x"; done >> "$Q"; printf '\n' >> "$Q"; }
# expect NAME WANT DIR [lint args]: rc == 1 (a finding), WANT in the output, and the summary line present
expect() { local name="$1" want="$2" d="$3"; shift 3; enq neg "$name" "$want" "$d" "$@"; }
# refuse NAME WANT DIR [lint args]: rc == 2 (refused, nothing checked: never 1, never 0), WANT in the output
refuse() { local name="$1" want="$2" d="$3"; shift 3; enq refuse "$name" "$want" "$d" "$@"; }
# accepts NAME DIR [lint args]: rc == 0
accepts() { local name="$1" d="$2"; shift 2; enq pos "$name" "" "$d" "$@"; }
# exact NAME WANT DIR [lint args]: rc == 0 and the output is exactly WANT
exact() { local name="$1" want="$2" d="$3"; shift 3; enq exact "$name" "$want" "$d" "$@"; }
fresh() { rm -rf "${tmp:?}/$1"; mkdir -p "$tmp/$1"; cp "$fx"/*.md "$tmp/$1"/; }
# mutant NAME FILE SED-EXPR WANT: one card mutated by sed (asserted applied)
mutant() {
  local name="$1" file="$2" expr="$3" want="$4"
  fresh "$name"; local d="$tmp/$name"
  sed -i.bak "$expr" "$d/$file" && rm -f "$d/$file.bak"
  if cmp -s "$d/$file" "$fx/$file"; then fail "$name: mutation not applied"; return; fi
  expect "$name" "$want" "$d" --index "$idx"
}

exact control "card-lint: 2 ok" "$fx" --index "$idx"
accepts "control --no-index" "$fx" --no-index
refuse no-index-flag "no cite index" "$fx"
refuse index-unreadable "unreadable" "$fx" --index "$tmp/none.tsv"
refuse usage-no-dir "usage: card-lint.py" "$tmp/no-such-dir" --index "$idx"
printf 'paper:other\tx\n' > "$tmp/idx2.tsv"
expect cite-not-in-index2 "is not a row of the index" "$fx" --index "$tmp/idx2.tsv"
# a full paper: registry row (more than id+title) needs a direct link in column 6: an https URL or doi:10.x
pr() { printf 'paper:memcache-at-scale\tScaling Memcache\tNishtala et al.\t2013\tNSDI\t%s\tdistributed\tcaching\n' "$1"; }
{ printf 'ddia2:ch05\tReplication\n'; pr 'n/a (no stable direct link verified)'; } > "$tmp/idx-nolink.tsv"
expect paper-row-no-direct-link "paper row paper:memcache-at-scale has no direct link in column 6" "$fx" --index "$tmp/idx-nolink.tsv"
{ printf 'ddia2:ch05\tReplication\n'; pr 'https://doi.org/10.1109/HOTOS.2001.990058'; } > "$tmp/idx-url.tsv"
accepts paper-row-https-link "$fx" --index "$tmp/idx-url.tsv"
{ printf 'ddia2:ch05\tReplication\n'; pr 'doi:10.1109/HOTOS.2001.990058'; } > "$tmp/idx-doi.tsv"
accepts paper-row-doi-link "$fx" --index "$tmp/idx-doi.tsv"
{ printf 'ddia2:ch05\tReplication\n'; printf 'paper:memcache-at-scale\tScaling Memcache\tNishtala\n'; } > "$tmp/idx-short.tsv"
expect paper-row-short-no-link "has no direct link in column 6" "$fx" --index "$tmp/idx-short.tsv"
# a [cite:] in a sibling references/*.md must be a row of the index (the reference file may not name an unregistered source)
mkdir -p "$tmp/refgood/cards" "$tmp/refgood/references" "$tmp/refbad/cards" "$tmp/refbad/references"
cp "$fx"/*.md "$tmp/refgood/cards/"; cp "$fx"/*.md "$tmp/refbad/cards/"
first_id="$(cut -f1 "$idx" | grep -v '^#' | grep -m1 .)"
printf 'A claim [cite: %s].\n' "$first_id" > "$tmp/refgood/references/r.md"
printf 'A claim [cite: paper:no-such-row].\n' > "$tmp/refbad/references/r.md"
accepts reference-cite-registered "$tmp/refgood/cards" --index "$idx"
expect reference-cite-unregistered "references/r.md: cite paper:no-such-row is not a row of the index" "$tmp/refbad/cards" --index "$idx"

# doc: sources (vendor documentation): row = id title vendor version url accessed section authoritative_for figure
DT=$'\t'
docrow() { local f=("doc:fx-doc" "Fixture manual" "Fixture Inc" "v1" "https://docs.example.com/fx" "2026-12-01" "Section 4.2 replica lag" "replication-lag-reads" "10 seconds"); local i; for i in "$@"; do f[${i%%=*}]="${i#*=}"; done; (IFS="$DT"; printf '%s\n' "${f[*]}"); }
docfx() {  # NAME ROW...: cards with the doc cite on the first card's Reversal trigger, an index with the doc row
  fresh "$1"; sed -i.bak '/^Reversal trigger:/s/$/ [cite: doc:fx-doc §Section 4.2]/' "$tmp/$1/$a" && rm -f "$tmp/$1/$a.bak"
  { cat "$idx"; shift; printf '%s\n' "$@"; } > "$tmp/$1.tsv"
}
docfx doc-ok "$(docrow)"; accepts doc-cite-passes "$tmp/doc-ok" --index "$tmp/doc-ok.tsv"
docfx doc-gone; expect doc-id-missing-from-index "cite doc:fx-doc unknown" "$tmp/doc-gone" --index "$tmp/doc-gone.tsv"
docfx doc-nourl "$(docrow 4=)"; expect doc-without-url "empty column url" "$tmp/doc-nourl" --index "$tmp/doc-nourl.tsv"
docfx doc-nosec "$(docrow 6=)"; expect doc-without-section "empty column section" "$tmp/doc-nosec" --index "$tmp/doc-nosec.tsv"
docfx doc-http "$(docrow 4=http://docs.example.com/fx)"; expect doc-url-not-https "is not an https:// URL" "$tmp/doc-http" --index "$tmp/doc-http.tsv"
docfx doc-date "$(docrow 5=yesterday)"; expect doc-date-not-iso "is not a YYYY-MM-DD date" "$tmp/doc-date" --index "$tmp/doc-date.tsv"
docfx doc-nofig "$(docrow 8=ten)"; expect doc-figure-without-number "holds no number" "$tmp/doc-nofig" --index "$tmp/doc-nofig.tsv"
docfx doc-short "$(printf 'doc:fx-doc\tFixture manual\tFixture Inc\tv1\thttps://docs.example.com/fx')"; expect doc-row-too-short "doc row needs 9 tab-separated columns" "$tmp/doc-short" --index "$tmp/doc-short.tsv"
docfx doc-noauth "$(docrow 7=)"; expect doc-without-authoritative-card "empty column authoritative_for" "$tmp/doc-noauth" --index "$tmp/doc-noauth.tsv"
docfx doc-unlisted "$(docrow 7=cache-aside-invalidation)"; expect doc-cited-by-unlisted-card "does not list" "$tmp/doc-unlisted" --index "$tmp/doc-unlisted.tsv"
docfx doc-ghost "$(docrow 7=replication-lag-reads,ghost-card)"; expect doc-names-unknown-card "authoritative_for names unknown card ghost-card" "$tmp/doc-ghost" --index "$tmp/doc-ghost.tsv"
docfx doc-uncited "$(docrow)"; sed -i.bak 's/ \[cite: doc:fx-doc §Section 4.2\]//' "$tmp/doc-uncited/$a" && rm -f "$tmp/doc-uncited/$a.bak"
expect doc-row-never-cited "that card does not cite it" "$tmp/doc-uncited" --index "$tmp/doc-uncited.tsv"

# bench: sources (a measurement this repo ran): row = id title harness results seed statistic scope authoritative_for figure
export CARD_LINT_ROOT="$tmp/broot"; mkdir -p "$tmp/broot/bench"; printf '# harness\n' > "$tmp/broot/bench/run.py"
printf 'seed = 7\nhit_gain_points = 0.48\n\n# table\n' > "$tmp/broot/bench/res.txt"
benchrow() { local f=("bench:fx-bench" "Fixture replay" "bench/run.py" "bench/res.txt" "7" "hit_gain_points" "synthetic trace, hit ratio only never latency" "replication-lag-reads" "0.48"); local i; for i in "$@"; do f[${i%%=*}]="${i#*=}"; done; (IFS="$DT"; printf '%s\n' "${f[*]}"); }
benchfx() {  # NAME ROW...: the first card cites the bench on its Reversal trigger
  fresh "$1"; sed -i.bak '/^Reversal trigger:/s/$/ [cite: bench:fx-bench]/' "$tmp/$1/$a" && rm -f "$tmp/$1/$a.bak"
  { cat "$idx"; shift; printf '%s\n' "$@"; } > "$tmp/$1.tsv"
}
benchfx bn-ok "$(benchrow)"; accepts bench-cite-passes "$tmp/bn-ok" --index "$tmp/bn-ok.tsv"
benchfx bn-gone; expect bench-id-missing-from-index "cite bench:fx-bench unknown" "$tmp/bn-gone" --index "$tmp/bn-gone.tsv"
benchfx bn-noharn "$(benchrow 2=bench/none.py)"; expect bench-harness-missing "harness bench/none.py is not a file of the repository" "$tmp/bn-noharn" --index "$tmp/bn-noharn.tsv"
benchfx bn-nores "$(benchrow 3=bench/none.txt)"; expect bench-results-missing "results bench/none.txt is not a file of the repository" "$tmp/bn-nores" --index "$tmp/bn-nores.tsv"
benchfx bn-dotdot "$(benchrow 2=../x.py)"; expect bench-path-escapes-root "is not a plain relative repo path" "$tmp/bn-dotdot" --index "$tmp/bn-dotdot.tsv"
benchfx bn-abs "$(benchrow 3=/etc/hosts)"; expect bench-absolute-path "is not a plain relative repo path" "$tmp/bn-abs" --index "$tmp/bn-abs.tsv"
benchfx bn-fig "$(benchrow 8=0.49)"; expect bench-figure-not-in-results "does not state 'hit_gain_points = 0.49'" "$tmp/bn-fig" --index "$tmp/bn-fig.tsv"
benchfx bn-stat "$(benchrow 5=other_stat)"; expect bench-statistic-not-in-results "does not state 'other_stat = 0.48'" "$tmp/bn-stat" --index "$tmp/bn-stat.tsv"
benchfx bn-seed "$(benchrow 4=seven)"; expect bench-seed-not-integer "is not an integer" "$tmp/bn-seed" --index "$tmp/bn-seed.tsv"
benchfx bn-scope "$(benchrow 6=synthetic)"; expect bench-scope-too-thin "must say in 5+ words what does not transfer" "$tmp/bn-scope" --index "$tmp/bn-scope.tsv"
benchfx bn-nofig "$(benchrow 8=ten)"; expect bench-figure-without-number "holds no number" "$tmp/bn-nofig" --index "$tmp/bn-nofig.tsv"
benchfx bn-short "$(printf 'bench:fx-bench\tFixture\tbench/run.py')"; expect bench-row-too-short "bench row needs 9 tab-separated columns" "$tmp/bn-short" --index "$tmp/bn-short.tsv"
benchfx bn-unlisted "$(benchrow 7=cache-aside-invalidation)"; expect bench-cited-by-unlisted-card "does not list" "$tmp/bn-unlisted" --index "$tmp/bn-unlisted.tsv"
benchfx bn-uncited "$(benchrow)"; sed -i.bak 's/ \[cite: bench:fx-bench\]//' "$tmp/bn-uncited/$a" && rm -f "$tmp/bn-uncited/$a.bak"
expect bench-row-never-cited "that card does not cite it" "$tmp/bn-uncited" --index "$tmp/bn-uncited.tsv"

mutant missing-cite $a '/^cite:/d' 'malformed cite'
mutant missing-decision $a '/^decision:/d' 'missing field decision'
mutant unknown-module $a 's/^tools: .*/tools: db-postgres, db-nonexistent/' 'unknown module id db-nonexistent'
mutant tools-empty-by-omission $a 's/^tools: .*/tools:/' 'tools is empty'
mutant tools-none-beside-module $a 's/^tools: .*/tools: none, db-postgres/' 'must stand alone'
fresh tn; sed -i.bak 's/^tools: .*/tools: none/' "$tmp/tn/$a" && rm -f "$tmp/tn/$a.bak"
accepts tools-none-is-an-explicit-answer "$tmp/tn" --index "$idx"
mutant bullet-unknown-module $a 's/\[tools: db-postgres\]/[tools: db-nope]/' 'unknown module id db-nope'
mutant broken-related $a 's/^related: .*/related: no-such-card/' 'broken related link no-such-card'
mutant broken-superseded $a 's/^related: .*/&\nsuperseded_by: no-such-card/' 'broken superseded_by link no-such-card'
mutant id-vs-filename $a 's/^id: .*/id: something-else/' 'differs from file name'
mutant repeated-key $a 's/^decision: .*/&\ndecision: again/' 'repeated key decision'
mutant unknown-key $a 's/^related: .*/&\nmood: calm/' 'unknown key mood'
mutant bad-evidence $a 's/^evidence: .*/evidence: certain/' 'evidence'
mutant missing-edition $a '/^edition:/d' 'missing field edition'
mutant wrong-edition $a 's/^edition: .*/edition: 1e/' 'does not match cite'
mutant no-when $a '/^## When/d' "section 'When'"
mutant empty-avoid $a '/^- Serving/d;/^- Sizing/d' "section 'Avoid'"
mutant no-alternatives $a '/^## Alternatives/,$d' "section 'Alternatives'"
mutant alt-without-module $a 's/, built with db-postgres//' 'names no module id'
mutant no-preconditions $a '/^Preconditions:/d' "'Preconditions:'"
mutant na-without-reason $b 's/^Scale: .*/Scale: n\/a/' 'needs a reason'
mutant choose-bullet-no-cite $a '/^- Route/s/ \[cite: .*$//' 'Choose bullet without [cite'
mutant bullet-cite-not-in-index $a '/^- Route/s/ddia2:ch05.2/ddia2:ch09/' 'cite ddia2:ch09 unknown'
mutant no-reversal-trigger $a '/^Reversal trigger:/d' "no 'Reversal trigger:' line"
mutant reversal-no-number $a '/^Reversal trigger:/s/[0-9]//g' 'Reversal trigger names no numeric threshold'
mutant reversal-no-source $a '/^Reversal trigger:/s/ \[cite: [^]]*\]//' 'Reversal trigger has neither'
mutant reversal-own-short $a '/^Reversal trigger:/s/\[cite: [^]]*\]/[own: too short]/' 'Reversal trigger [own: ...] reason under 5 words'
mutant scale-no-digit $b 's/^Scale: .*/Scale: Pays off above a high read rate. [own: assuming a high read rate pays for the extra hop]/' 'no numeric threshold'
mutant fenced-heading $a 's/^## Avoid/```\n## Avoid\n```/' "section 'Avoid'"

L="one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty twentyone twentytwo twentythree twentyfour twentyfive twentysix"
P='^Preconditions:.*'
mutant long-quote $a "s/$P/Preconditions: the text says \"$L\" here./" 'quoted span of 26 words'
mutant long-curly $a "s/$P/Preconditions: the text says \xe2\x80\x9c$L\xe2\x80\x9d here./" 'quoted span of 26 words'
mutant long-single $a "s/$P/Preconditions: the text says '$L' here./" 'quoted span of 26 words'
mutant long-backtick $a "s/$P/Preconditions: the text says \`$L\` here./" 'quoted span of 26 words'
mutant long-italic $a "s/$P/Preconditions: the text says *$L* here./" 'quoted span of 26 words'
mutant long-underscore $a "s/$P/Preconditions: the text says _${L}_ here./" 'quoted span of 26 words'
mutant long-blockquote $a "s/$P/Preconditions: ok\n\n> $L/" 'quoted span of 26 words'
h1="${L% thirteen*}"; h2="thirteen${L#*thirteen}"
mutant long-multiline $a "s/$P/Preconditions: ok \"$h1\n$h2\"/" 'quoted span of 26 words'
mutant long-blank-split-blockquote $a "s/$P/Preconditions: ok\n\n> $h1\n\n> $h2/" 'quoted span of 26 words'
mutant long-fence $a "s/$P/Preconditions: ok\n\`\`\`\n$L\n\`\`\`/" 'quoted span of'

# --- placeholders, applicability, structure, code fences, supersession, alternatives, nested bullets
mutant placeholder-na $b 's/^Scale: .*/Scale: n\/a\./' 'needs a reason of 5+ words'
mutant placeholder-short-reason $b 's/^Scale: .*/Scale: n\/a - too small/' 'needs a reason of 5+ words'
mutant scale-no-number $b 's/^Scale: .*/Scale: Pays off when the system is quite big overall./' "no number or comparison word"
mutant two-choose $a '/^- Pin reads/d' "section 'Choose' needs at least 3"
mutant one-avoid $a '/^- Sizing/d' "section 'Avoid' needs at least 2"
mutant prose-in-choose $a 's/^## Choose/&\nAlways pick the leader for every read./' 'Choose line outside a bullet'
mutant subbullet-no-cite $a '/^- Cap follower/s/$/\n  - a nested rule without its own cite/' 'Choose bullet without [cite'
mutant indented-prose-after-blank $a '/^- Cap follower/s/$/\n\n  indented prose after a blank line/' 'Choose line outside a bullet'
fresh dlink; mkdir "$tmp/dlink-real"; cp "$fx/$b" "$tmp/dlink-real/"; ln -s "$tmp/dlink-real" "$tmp/dlink/sub"
expect symlink-dir 'sub: symlink' "$tmp/dlink" --index "$idx"
fresh subok; sed -i.bak '/^- Cap follower/s/$/\n  - a nested rule [cite: ddia2:ch05.2]/' "$tmp/subok/$a" && rm -f "$tmp"/subok/*.bak
accepts "nested bullet with cite refused" "$tmp/subok" --index "$idx"
fresh naok; sed -i.bak 's/^Scale: .*/Scale: n\/a - holds at any size with no tuning/' "$tmp/naok/$b" && rm -f "$tmp"/naok/*.bak
accepts "n/a with reason refused" "$tmp/naok" --index "$idx"
mutant superseded-self $a 's/^related: .*/&\nsuperseded_by: replication-lag-reads/' 'superseded_by is itself or forms a cycle'
fresh cyc; sed -i.bak 's/^related: .*/&\nsuperseded_by: cache-aside-invalidation/' "$tmp/cyc/$a"; sed -i.bak 's/^related: .*/&\nsuperseded_by: replication-lag-reads/' "$tmp/cyc/$b"; rm -f "$tmp"/cyc/*.bak
expect superseded-cycle 'forms a cycle' "$tmp/cyc" --index "$idx"
mutant alt-no-real-module $a '/^- Synchronous/s/.*/- Synchronous replication to one follower; none in tree./;/^- Session pinning/d' 'names no existing module id'
mutant alt-none-short $a 's/^related: .*/&\nalternatives: none/;/^- Synchronous/d;/^- Session/d;/^- Quorum/d;s/^## Alternatives/&\nToo short./' 'needs a 10+ word explanation'
mutant alt-header-bad $a 's/^related: .*/&\nalternatives: maybe/' "must be 'none' or absent"
fresh altnone; sed -i.bak -e 's/^related: .*/&\nalternatives: none/' -e '/^- /{/built with\|none in tree/d;}' "$tmp/altnone/$a"; rm -f "$tmp"/altnone/*.bak
sed -i.bak 's/^## Alternatives/&\nNothing else fits here because the store offers only this one replication mode today./' "$tmp/altnone/$a"; rm -f "$tmp"/altnone/*.bak
accepts "alternatives none with explanation refused" "$tmp/altnone" --index "$idx"

BT='```'
code41="$(printf 'k: 1\\n%.0s' $(seq 41))"; code41="${code41%\\n}"
prose='this is a plain sentence of prose that has no code punctuation in it at all'
mutant fence-untagged $a "s/^## Trade-offs/${BT}\n$L\n${BT}\n&/" 'quoted span of'
mutant fence-tilde $a "s/^## Trade-offs/~~~yaml\n$L\n~~~\n&/" 'quoted span of'
mutant fence-too-long $a "s/^## Trade-offs/${BT}yaml\n$code41\n${BT}\n&/" 'code fence of 41 lines'
mutant fence-prose-line $a "s/^## Trade-offs/${BT}yaml\n$prose\n${BT}\n&/" 'max 10 in one'
mutant indented-block $a "s/^## Trade-offs/\n    $h1\n\n    $h2\n&/" 'quoted span of'
mutant html-comment $a "s/^## Trade-offs/<!-- $L -->\n&/" 'quoted span of'


# --- thresholds / own marker
mutant no-thresholds $a '/^thresholds:/d' 'missing field thresholds'
mutant bad-thresholds $a 's/^thresholds: .*/thresholds: guessed/' 'thresholds'
mutant derived-numbers-no-own $a '/^- Route/s/ \[own: [^]]*\]//;/^- Route/s/ \[cite: [^]]*\]//' 'Choose bullet without [cite'
mutant derived-when-numbers-no-own-no-cite $a '/^Scale:/s/ \[own: [^]]*\]//' 'has numbers but neither [cite'
fresh whencite; sed -i.bak '/^Scale:/s/\[own: [^]]*\]/[cite: ddia2:ch05.2]/' "$tmp/whencite/$a" && rm -f "$tmp"/whencite/*.bak
accepts "derived Scale with a cite and no own refused" "$tmp/whencite" --index "$idx"
fresh citeonly; sed -i.bak '/^- Route/s/ \[own: [^]]*\]//' "$tmp/citeonly/$a" && rm -f "$tmp"/citeonly/*.bak
accepts "derived bullet with a cite and no own refused" "$tmp/citeonly" --index "$idx"
# every [cite:] anywhere is checked against the index (one function), not only bullet cites
mutant bogus-cite-scale $a '/^Scale:/s/\[own: [^]]*\]/[cite: paper:bogus-xyz]/' 'cite paper:bogus-xyz unknown'
mutant bogus-cite-preconditions $a '/^Preconditions:/s/\[own: [^]]*\]/[cite: paper:bogus-xyz]/' 'cite paper:bogus-xyz unknown'
mutant bogus-cite-failure-mode $a 's/^## Failure modes/&\nSee also [cite: paper:bogus-xyz] for the detail./' 'cite paper:bogus-xyz unknown'
# a number on a Preconditions/Scale line needs a cite or an own, whichever thresholds says
mutant stated-when-bare-number $a 's/^thresholds: .*/thresholds: stated/;/^Scale:/s/ \[own: [^]]*\]//' "has numbers but neither [cite"
mutant derived-when-bare-number $a '/^Preconditions:/s/ \[own: [^]]*\]//' "has numbers but neither [cite"
# the header is a declaration checked for consistency with the tags
mutant stated-no-cited-number $a 's/^thresholds: .*/thresholds: stated/;s/ \[cite: ddia2:ch05.2\]//' 'thresholds: stated but no numeric line carries'
mutant derived-no-own-at-all $a 's/ \[own: [^]]*\]//' 'thresholds: derived but the card carries no [own'
# derived whose only [own:] sits on a non-numeric line passes (the header declares a planning judgement exists)
fresh ownnonnum; sed -i.bak 's/ \[own: [^]]*\]//;/^Preconditions:/s/$/ [cite: ddia2:ch05.2]/;/^Scale:/s/$/ [cite: ddia2:ch05.2]/;s/^## Failure modes/&\nWatch the lag graph for drift. [own: this signal is our own planning judgement]/' "$tmp/ownnonnum/$a" && rm -f "$tmp"/ownnonnum/*.bak
accepts "derived with own only on a non-numeric line refused" "$tmp/ownnonnum" --index "$idx"
# dotfile .md: skipped but announced on stderr
fresh dotnote; cp "$fx/$a" "$tmp/dotnote/.hidden.md"
dn="$(run "$tmp/dotnote" --index "$idx")"
if grep -q '^NOTE skipped dotfile .hidden.md' <<<"$dn"; then pass; else fail "dotfile NOTE missing"; fi
# static: every find over the cards dir in the skill text excludes dotfiles
findcheck() { local f o bad=0; for f in "$@"; do o=$(grep -n 'find .*cards' "$f" | grep -vF "! -name '.*'" || true); [ -n "$o" ] && bad=1; done; return $bad; }
if findcheck "$here/prod-architect/SKILL.md" "$here"/prod-architect/references/*; then pass; else fail "SKILL.md/references: cards find without dotfile exclusion"; fi
mkdir -p "$tmp/skillmut"; sed "s/ ! -name '\.\*'//" "$here/prod-architect/SKILL.md" > "$tmp/skillmut/SKILL.md"
if cmp -s "$tmp/skillmut/SKILL.md" "$here/prod-architect/SKILL.md"; then fail "skill find mutation not applied"; elif findcheck "$tmp/skillmut/SKILL.md"; then fail "skill find mutant not caught"; else pass; fi
# unreadable card: that file is a finding, the others are still linted, the run does not stop
fresh unread; chmod 000 "$tmp/unread/$a"
if [ -r "$tmp/unread/$a" ]; then fail "unreadable: chmod 000 file still readable (root?)"; else
  expect unreadable-card "$a: unreadable: PermissionError" "$tmp/unread" --index "$idx"
  fresh unread2; chmod 000 "$tmp/unread2/$a"; sed -i.bak 's/^decision: .*//' "$tmp/unread2/$b" && rm -f "$tmp"/unread2/*.bak
  expect unreadable-others-still-linted "missing field decision" "$tmp/unread2" --index "$idx"
  fresh unread3; chmod 000 "$tmp/unread3/$a"
  u3="$(run "$tmp/unread3" --index "$idx")"
  if grep -q 'internal error\|broken related' <<<"$u3"; then fail "unreadable: run stopped or cascaded"; else pass; fi
fi
fresh dotfile; : > "$tmp/dotfile/.$a.swp"; : > "$tmp/dotfile/.#$a"; cp "$fx/$a" "$tmp/dotfile/.hidden.md"
exact "dotfiles are not cards" "card-lint: 2 ok" "$tmp/dotfile" --index "$idx"
fresh straymd; printf 'not a card\n' > "$tmp/straymd/notes.md"
expect stray-nondot-md-still-fails 'notes.md: no or unterminated header' "$tmp/straymd" --index "$idx"
fresh straytxt; cp "$fx/$a" "$tmp/straytxt/stray.txt"
expect stray-nondot-not-a-card 'stray.txt: not a card' "$tmp/straytxt" --index "$idx"
mutant own-too-short $a '/^- Route/s/\[own: [^]]*\]/[own: ours]/' 'reason under 5 words'
fresh statedok; sed -i.bak 's/^thresholds: .*/thresholds: stated/;/^- Route/s/ \[own: [^]]*\]//' "$tmp/statedok/$a" && rm -f "$tmp"/statedok/*.bak
accepts "stated thresholds with numbers refused" "$tmp/statedok" --index "$idx"
fresh ownonly; sed -i.bak '/^- Route/s/ \[cite: [^]]*\]//' "$tmp/ownonly/$a" && rm -f "$tmp"/ownonly/*.bak
accepts "own-only bullet refused" "$tmp/ownonly" --index "$idx"

# --- prose smuggled into a tagged fence (each bypass RED, real configs GREEN)
w11="alpha beta gamma delta epsilon zeta eta theta iota kappa lambda"
mutant fence-wrapped-prose $a "s/^## Trade-offs/${BT}yaml\n$w11\n$w11\n$w11\n${BT}\n&/" 'max 10 in one'
mutant fence-go-slash-prose $a "s/^## Trade-offs/${BT}go\n\/\/ $w11\n\/\/ $w11\n\/\/ $w11\n${BT}\n&/" 'max 10 in one'
mutant fence-sql-dash-prose $a "s/^## Trade-offs/${BT}sql\n-- $w11\n-- $w11\n-- $w11\n${BT}\n&/" 'max 10 in one'
mutant fence-block-comment-prose $a "s/^## Trade-offs/${BT}sql\n\/* $w11 $w11 $w11 *\/\n${BT}\n&/" 'max 10 in one'
fresh yml12; y12="$(printf 'k%s: %s\\n' 1 1 2 2 3 3 4 4 5 5 6 6 7 7 8 8 9 9 10 10 11 11 12 12)"
sed -i.bak "s/^## Trade-offs/${BT}yaml\n# window in seconds\n$y12\n# lease in seconds\nz: 1 # eject bound\n${BT}\n&/" "$tmp/yml12/$a" && rm -f "$tmp"/yml12/*.bak
accepts "12-line yaml with short comments refused" "$tmp/yml12" --index "$idx"
fresh sql30; q30="$(printf 'SELECT c%s, d%s FROM t%s WHERE id = %s;\\n' 1 1 1 1 2 2 2 2 3 3 3 3 4 4 4 4 5 5 5 5 6 6 6 6 7 7 7 7 8 8 8 8 9 9 9 9 10 10 10 10 11 11 11 11 12 12 12 12 13 13 13 13 14 14 14 14 15 15 15 15 16 16 16 16 17 17 17 17 18 18 18 18 19 19 19 19 20 20 20 20 21 21 21 21 22 22 22 22 23 23 23 23 24 24 24 24 25 25 25 25 26 26 26 26 27 27 27 27 28 28 28 28 29 29 29 29 30 30 30 30)"
sed -i.bak "s/^## Trade-offs/${BT}sql\n$q30\n${BT}\n&/" "$tmp/sql30/$a" && rm -f "$tmp"/sql30/*.bak
accepts "30-line sql refused" "$tmp/sql30" --index "$idx"


# --- natural-language bound in tagged fences (comments, literals, values; whatever punctuation the line holds)
w9="alpha beta gamma delta epsilon zeta eta theta iota"; w12="$w11 mu"
mutant fence-semicolon-prose $a "s/^## Trade-offs/${BT}yaml\n$w11;\n$w11;\n${BT}\n&/" 'max 10 in one'
mutant fence-value-paren $a "s/^## Trade-offs/${BT}yaml\ntext: $w11 more words (x)\n${BT}\n&/" 'max 10 in one'
mutant fence-sql-literal-30 $a "s/^## Trade-offs/${BT}sql\nSELECT '$w11 $w11 kappa lambda mu nu xi omicron pi rho';\n${BT}\n&/" 'max 10 in one'
mutant fence-sql-literals-split $a "s/^## Trade-offs/${BT}sql\nSELECT '$w9', '$w9', '$w9', '$w9', '$w9', '$w9', '$w9';\n${BT}\n&/" 'natural-language words'
mutant fence-sql-dollar $a "s/^## Trade-offs/${BT}sql\nDO \$\$ $w11 more \$\$;\n${BT}\n&/" 'max 10 in one'
mutant fence-sh-heredoc $a "s/^## Trade-offs/${BT}sh\ncat <<EOF\n$w11 more\nEOF\n${BT}\n&/" 'max 10 in one'
mutant fence-comment-12 $a "s/^## Trade-offs/${BT}yaml\n# $w12\n${BT}\n&/" 'max 10 in one'
mutant fence-comments-61 $a "s/^## Trade-offs/${BT}yaml\n# $w9\n# $w9\n# $w9\n# $w9\n# $w9\n# $w9\n# $w9\n${BT}\n&/" 'natural-language words'
mutant when-own-short $a '/^Preconditions:/s/\[own: [^]]*\]/[own: ours]/' 'reason under 5 words'
{ echo "${BT}ini"; for i in $(seq 1 25); do if [ $i -le 11 ]; then echo "setting_$i = $i   # keep the value very low"; else echo "setting_$i = $i"; fi; done; echo "${BT}"; } > "$tmp/ini.snip"
cat > "$tmp/k8s.snip" <<'K8S'
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: read-router
  labels:
    app: read-router
spec:
  replicas: 3
  selector:
    matchLabels:
      app: read-router
  template:
    metadata:
      labels:
        app: read-router
    spec:
      containers:
        - name: router
          image: registry.example/read-router:1.4.2
          ports:
            - containerPort: 8080
          env:
            - name: MAX_REPLICA_LAG_S
              value: "2"
            - name: EJECT_LAG_S
              value: "10"
          resources:
            requests:
              cpu: 250m
              memory: 128Mi
            limits:
              cpu: "1"
              memory: 256Mi
```
K8S
for g in ini k8s; do fresh $g; sed -i.bak "/^## Trade-offs/r $tmp/$g.snip" "$tmp/$g/$a" && rm -f "$tmp/$g"/*.bak
  accepts "real $g config refused" "$tmp/$g" --index "$idx"; done


mutant empty-decision $a 's/^decision: .*/decision:/' 'missing decision'
mutant fence-unclosed-quote $a "s/^## Trade-offs/${BT}yaml\nnote: don't $w11 more\n${BT}\n&/" 'max 10 in one'
mutant fence-double-quoted $a "s/^## Trade-offs/${BT}go\nx := \"$w11 more\"\n${BT}\n&/" 'max 10 in one'
mutant fence-backtick-literal $a "s/^## Trade-offs/${BT}go\nx := \`$w11 more\`\n${BT}\n&/" 'max 10 in one'
mutant scale-own-supplies-number $b 's/^Scale: .*/Scale: Pays off when the system is quite big overall. [own: the 10 times bound is our guess here]/' 'no number or comparison word'
fresh hashmid; sed -i.bak "s/^## Trade-offs/${BT}sh\necho a#$w11 mu\n${BT}\n&/" "$tmp/hashmid/$a" && rm -f "$tmp"/hashmid/*.bak
accepts "mid-token hash treated as comment" "$tmp/hashmid" --index "$idx"


# --- rule: prose lines (function words), value counting, per-card caps
rl() { local n=$1 i; shift; for ((i = 0; i < n; i++)); do printf '%s\n' "$*"; done; }
mkfence() { { echo "${BT}$2"; cat; echo "${BT}"; } > "$tmp/$1.snip"; }
# withsnips NAME DROP SNIP...: fresh card, DROP=1 removes its own fence, then each snippet goes under Trade-offs
withsnips() { local name="$1" drop="$2" f; shift 2; fresh "$name"
  [ "$drop" = 1 ] && sed -i.bak "/^${BT}yaml/,/^${BT}\$/d" "$tmp/$name/$a"
  for f in "$@"; do sed -i.bak "/^## Trade-offs/r $tmp/$f.snip" "$tmp/$name/$a"; done; rm -f "$tmp/$name"/*.bak; }
P12="the data of to alpha beta gamma delta epsilon zeta eta theta"
rl 5 "$P12" | mkfence p5 sql;  withsnips prose-60 1 p5;  accepts prose-lines-60-ok "$tmp/prose-60" --index "$idx"
{ rl 5 "$P12"; echo "-- one"; } | mkfence p61 sql; withsnips prose-61 1 p61; expect prose-lines-61 'natural-language words' "$tmp/prose-61" --index "$idx"
rl 10 "the the the of alpha beta gamma delta epsilon zeta" | mkfence p2 sql; withsnips prose-2d 1 p2; accepts two-distinct-function-words-ok "$tmp/prose-2d" --index "$idx"
rl 7 "the_old_cat_you_mat_to_all_now_ok_so" | mkfence pu sql; withsnips prose-us 1 pu; expect prose-underscore-split 'natural-language words' "$tmp/prose-us" --index "$idx"
rl 6 "$P12" | mkfence pg go; withsnips prose-go 1 pg; expect prose-lines-go 'natural-language words' "$tmp/prose-go" --index "$idx"
rl 30 "k: alpha beta" | mkfence v30 yaml; withsnips val-30 1 v30; accepts values-60-ok "$tmp/val-30" --index "$idx"
rl 31 "k: alpha beta" | mkfence v31 yaml; withsnips val-31 1 v31; expect values-62 'natural-language words' "$tmp/val-31" --index "$idx"
rl 40 "k: alpha ab" | mkfence v1q yaml; withsnips val-1q 1 v1q; accepts one-qualifying-word-ok "$tmp/val-1q" --index "$idx"
{ rl 20 "image: postgres"; rl 20 "enabled: true"; } | mkfence vimg yaml; withsnips val-img 1 vimg; accepts single-word-values-ok "$tmp/val-img" --index "$idx"
rl 31 "k: abc def" | mkfence v3 yaml; withsnips val-3l 1 v3; expect three-letter-values-62 'natural-language words' "$tmp/val-3l" --index "$idx"
{ echo "# one two three four five six seven eight nine ten"; echo "k: one two three four five six seven eight nine ten"; } | mkfence u10 yaml; withsnips unit-10 1 u10; accepts unit-of-10-words-ok "$tmp/unit-10" --index "$idx"
rl 15 "k: alpha beta ab cd" | mkfence v15 yaml; withsnips val-15 1 v15; accepts values-all-words-60-ok "$tmp/val-15" --index "$idx"
rl 16 "k: alpha beta ab cd" | mkfence v16 yaml; withsnips val-16 1 v16; expect values-all-words-64 'natural-language words' "$tmp/val-16" --index "$idx"
rl 1 "k: v" | mkfence f1 yaml; withsnips fences-3 0 f1 f1; accepts three-fences-ok "$tmp/fences-3" --index "$idx"
withsnips fences-4 0 f1 f1 f1; expect four-fences 'card has 4 fences' "$tmp/fences-4" --index "$idx"
{ rl 20 "k: alpha beta"; } | mkfence w40 yaml; { rl 20 "k: alpha beta"; echo "# one"; } | mkfence w41 yaml
withsnips words-120 1 w40 w40 w40; accepts card-words-120-ok "$tmp/words-120" --index "$idx"
withsnips words-121 1 w40 w40 w41; expect card-words-121 'card fences hold 121' "$tmp/words-121" --index "$idx"

# 25 words is allowed
fresh boundary; sed -i.bak "s/$P/Preconditions: the text says \"${L% twentysix}\" here./" "$tmp/boundary/$a" && rm -f "$tmp"/boundary/*.bak
accepts "boundary 25 words" "$tmp/boundary" --index "$idx"

fresh dup; sed -i.bak 's/^id: .*/id: replication-lag-reads/' "$tmp/dup/$b" && rm -f "$tmp"/dup/*.bak
expect duplicate-id 'duplicate id replication-lag-reads' "$tmp/dup" --index "$idx"
fresh stray; : > "$tmp/stray/notes.txt"
expect stray-file 'notes.txt: not a card' "$tmp/stray" --index "$idx"
fresh upper; cp "$fx/$b" "$tmp/upper/x.MD"
expect upper-ext 'x.MD: not a card' "$tmp/upper" --index "$idx"
fresh link; ln -s "$fx/$b" "$tmp/link/lnk.md"
expect symlink 'lnk.md: symlink' "$tmp/link" --index "$idx"
fresh sub; mkdir "$tmp/sub/papers"; cp "$fx/$b" "$tmp/sub/papers/"; rm "$tmp/sub/$b"
exact subdir-walked "card-lint: 2 ok" "$tmp/sub" --index "$idx"
fresh utf8; printf '\xff\xfe\n' > "$tmp/utf8/bad.md"
expect invalid-utf8 'bad.md: invalid UTF-8' "$tmp/utf8" --index "$idx"
fresh mods; mkdir -p "$tmp/m/only-one" "$tmp/m/noid"; printf '{"id": "only-one"}\n' > "$tmp/m/only-one/module.json"
expect module-ids-from-tree 'unknown module id db-postgres' "$tmp/mods" --index "$idx" --modules "$tmp/m"
wait
printf '{"name": "x"}\n' > "$tmp/m/noid/module.json"
expect module-json-without-id 'module.json unreadable or without id' "$tmp/mods" --index "$idx" --modules "$tmp/m"
mkdir -p "$tmp/empty"; refuse empty-dir 'no cards' "$tmp/empty" --index "$idx"

# HTML comments are not card content; index.tsv/ledger only at the top; tab in a header value; module tree defects
mutant commented-cite $a '/^- Route/s/ \[cite: .*$/ <!-- & -->/' 'Choose bullet without [cite'
mutant tab-in-header $a "s/^decision: .*/decision: one$(printf '\t')two/" 'tab inside header value of decision'
fresh nested; mkdir "$tmp/nested/ddia"; : > "$tmp/nested/ddia/index.tsv"
expect nested-index 'ddia/index.tsv: not a card' "$tmp/nested" --index "$idx"
mkdir -p "$tmp/m2/db-postgres" "$tmp/m2/nojson" "$tmp/m2/other" "$tmp/m2/cache-redis" "$tmp/m2/cache-memcached"
for m in db-postgres cache-redis cache-memcached; do printf '{"id": "%s"}\n' "$m" > "$tmp/m2/$m/module.json"; done
printf '{"id": "db-postgres"}\n' > "$tmp/m2/other/module.json"
expect module-dir-without-json 'module dir without module.json' "$fx" --index "$idx" --modules "$tmp/m2"
expect module-id-vs-dirname 'differs from its dir name' "$fx" --index "$idx" --modules "$tmp/m2"
expect module-duplicate-id 'duplicate module id db-postgres' "$fx" --index "$idx" --modules "$tmp/m2"

# --- library-wide [own:] reasons: a clause shared by more than 10 reasons is padding (tripwire, not a quality proof);
# filler = a stock label phrase after removing numbers and units; ratchet.tsv carries max-filler / max-header-unbacked
cat > "$tmp/pad.py" <<'PY'
import re, sys
d, mode, n = sys.argv[1], sys.argv[2], int(sys.argv[3])
files = [d + "/replication-lag-reads.md", d + "/cache-aside-invalidation.md"]
extra = [("- Serving", 0), ("- Sizing", 0), ("- Writing the new", 1), ("- Setting no", 1)]
cnt = [0]
def reason(core):
    cnt[0] += 1
    if mode == "case":
        return core + (", and so the figure holds at this stage of growth" if cnt[0] % 2 else ", AND SO THE FIGURE HOLDS AT THIS STAGE OF GROWTH")
    if mode == "tail":
        return core + ", and so the figure holds at this stage of growth"
    if mode == "head":
        return "the same opening clause here, " + core
    return core + ", marker%d stage of growth" % cnt[0]  # only the last 3 words repeat
for i, f in enumerate(files):
    t = open(f).read()
    t = re.sub(r"\[own: ([^\]]*)\]", lambda m: "[own: " + reason(m.group(1)) + "]", t)
    out = []
    for ln in t.split("\n"):
        for pre, which in extra:
            if which == i and ln.startswith(pre) and cnt[0] < n:
                ln += " [own: " + reason("extra claim number %d about the lag window" % cnt[0]) + "]"
        out.append(ln)
    open(f, "w").write("\n".join(out))
PY
padded() { fresh "$1"; python3 -I -B "$tmp/pad.py" "$tmp/$1" "$2" "$3"; }
padded tail10 tail 10; accepts tail-shared-by-10-ok "$tmp/tail10" --index "$idx"
padded tail11 tail 11; expect tail-shared-by-11 'ends 11 reasons (max 10)' "$tmp/tail11" --index "$idx"
expect tail-names-the-clause 'stage of growth' "$tmp/tail11" --index "$idx"
padded head10 head 10; accepts head-shared-by-10-ok "$tmp/head10" --index "$idx"
padded head11 head 11; expect head-shared-by-11 'starts 11 reasons (max 10)' "$tmp/head11" --index "$idx"
padded tail3x11 tail3 11; expect three-word-tail-shared-by-11 "the tail 'stage of growth' ends 11 reasons" "$tmp/tail3x11" --index "$idx"
padded tailcase case 11; expect tail-normalised-to-lower-case 'ends 11 reasons (max 10)' "$tmp/tailcase" --index "$idx"
OWNP='s#\[own: below 10 to 1 the leader[^]]*\]#[own: REASON]#'
withreason() { local name="$1" r="$2"; fresh "$name"; sed -i.bak "${OWNP/REASON/$r}" "$tmp/$name/$a" && rm -f "$tmp/$name"/*.bak
  if cmp -s "$tmp/$name/$a" "$fx/$a"; then fail "$name: mutation not applied"; fi; }
for r in "planning heuristic, tune per workload" "the 20 to 1 ratio and the budget are planning heuristics" "planning heuristic, tune per workload x1" \
         "planning heuristic, tune per workload 1+0" "planning heuristic, tune per workload 1/1" "planning heuristic, tune per workload 5 x 1"; do
  fi=$((${fi:-0} + 1)); nm="filler-$fi"; withreason "$nm" "$r"
  expect "$nm" 'is filler: a real reason is arithmetic (two operands and an operator that changes the value' "$tmp/$nm" --index "$idx"
done
withreason fillrat "planning heuristic, tune per workload"; printf '# max-filler: 1\n' > "$tmp/fillrat/ratchet.tsv"
accepts filler-within-ratchet-ok "$tmp/fillrat" --index "$idx"
withreason fillcount "planning heuristic, tune per workload"
expect filler-ratchet-count 'filler reasons: 1, ratchet max-filler in ratchet.tsv allows 0' "$tmp/fillcount" --index "$idx"
for r in "assumed 1000 rps per workload" "the target is 99.9% per 30 days" "derived from the 99.9% target" "1% of a 10 GB budget" \
         "budget of 4 hours per 30 days" "planning heuristic, tune per workload 30 x 24" "30 x 24 = 720 hours" "assuming 3 replicas, a lag budget of 2 seconds"; do
  ri=$((${ri:-0} + 1)); nm="reason-ok-$ri"; withreason "$nm" "$r"; accepts "$nm" "$tmp/$nm" --index "$idx"
done
# the header source must be cited by a decision bullet of the same card (ratcheted by max-header-unbacked)
HDR='s/^cite: .*/cite: paper:memcache-at-scale/;/^edition:/d'
mutant header-unbacked $a "$HDR" 'header cite paper:memcache-at-scale is not cited by any Choose/Avoid/Failure-modes bullet'
mutant header-unbacked-count $a "$HDR" 'header-unbacked cards: 1, ratchet max-header-unbacked in ratchet.tsv allows 0'
fresh hdrrat; sed -i.bak "$HDR" "$tmp/hdrrat/$a" && rm -f "$tmp"/hdrrat/*.bak; printf '# max-header-unbacked: 1\n' > "$tmp/hdrrat/ratchet.tsv"
accepts header-unbacked-within-ratchet-ok "$tmp/hdrrat" --index "$idx"
# ratchet.tsv itself: duplicate key, non-digit, malformed raise line
fresh rdup; printf '# max-filler: 1\n# max-filler: 2\n' > "$tmp/rdup/ratchet.tsv"; expect ratchet-duplicate-key 'duplicate key max-filler' "$tmp/rdup" --index "$idx"
fresh rnum; printf '# max-filler: many\n' > "$tmp/rnum/ratchet.tsv"; expect ratchet-non-digit 'is not a number of at most 6 digits' "$tmp/rnum" --index "$idx"
fresh rbig; printf '# max-filler: 99999999\n' > "$tmp/rbig/ratchet.tsv"; expect ratchet-absurd 'is not a number of at most 6 digits' "$tmp/rbig" --index "$idx"
fresh rrz; printf '# raise: max-filler 1->2 ok\n' > "$tmp/rrz/ratchet.tsv"; expect ratchet-raise-needs-reason 'a raise line is' "$tmp/rrz" --index "$idx"

# --dump: one machine-readable line per card (the coverage gate reads it); superseded_by in column 5
T=$'\t'; dump="$(run "$fx" --index "$idx" --dump)"
if [ "$(grep -c "^CARD" <<<"$dump")" = 2 ] \
   && grep -qF "CARD${T}replication-lag-reads${T}ddia2:ch05${T}db-postgres,cache-redis${T}${T}ddia2:ch05${T}ddia2:ch05:5${T}" <<<"$dump" \
   && grep -qF "CARD${T}cache-aside-invalidation${T}paper:memcache-at-scale${T}cache-memcached,cache-redis,db-postgres${T}${T}paper:memcache-at-scale${T}paper:memcache-at-scale:5${T}" <<<"$dump" \
   && [ "$(run "$fx" --index "$idx" | grep -c '^CARD')" = 0 ]; then pass; else fail "dump lines"; fi

# decision tools (column 9): header and [tools:] bullets only; a module named only in Alternatives is in column 4 and not in column 9,
# and `tools: none` adds no module to either column from the header
fresh dtl; sed -i.bak 's/^tools: .*/tools: none/;s/ \[tools: [^]]*\]//g' "$tmp/dtl/$a"; rm -f "$tmp"/dtl/*.bak
dtline="$(run "$tmp/dtl" --index "$idx" --dump | grep "^CARD${T}replication-lag-reads")"
fresh dtl2; sed -i.bak 's/^tools: .*/tools: none/' "$tmp/dtl2/$a"; rm -f "$tmp"/dtl2/*.bak
dtline2="$(run "$tmp/dtl2" --index "$idx" --dump | grep "^CARD${T}replication-lag-reads")"
if [ "$(awk -F'\t' '{ print $9 }' <<<"$dtline2")" = "db-postgres,cache-redis" ]; then pass; else fail "decision tools column keeps [tools:] bullets: $dtline2"; fi
if [ "$(awk -F'\t' '{ print NF }' <<<"$dtline")" = 9 ] && [ "$(awk -F'\t' '{ print ($4 != "" && $9 == "" && $4 !~ /none/) }' <<<"$dtline")" = 1 ]; then pass; else fail "decision tools column: $dtline"; fi

# a [tools:] on an AVOID bullet is not a tool of the decision: column 9 stays empty, column 4 keeps it
fresh dtl3; sed -i.bak 's/^tools: .*/tools: none/;s/ \[tools: [^]]*\]//g;/^- Serving/s/$/ [tools: db-postgres]/' "$tmp/dtl3/$a"; rm -f "$tmp"/dtl3/*.bak
dtline3="$(run "$tmp/dtl3" --index "$idx" --dump | grep "^CARD${T}replication-lag-reads")"
if [ "$(awk -F'\t' '{ print ($4 ~ /db-postgres/ && $9 == "") }' <<<"$dtline3")" = 1 ]; then pass; else fail "avoid-bullet tool counted as a decision tool: $dtline3"; fi

# decision-bullet counting for coverage: once per bullet whatever the tags, identical bullets once, struck/quoted text and
# Alternatives never; the fixture card counts 5 for ddia2:ch05 before and after these four tricks
fresh cnt
sed -i.bak '/^- Route/s/$/ [cite: ddia2:ch05.2]/;/^- Route/p;/^- Synchronous/s/$/ [cite: ddia2:ch05.2]/' "$tmp/cnt/$a"
sed -i.bak '/^- Route/a\
- Extra point about nothing. ~~[cite: ddia2:ch05]~~ `[cite: ddia2:ch05]` [own: assuming 3 replicas, one ejected follower leaves a quorum]' "$tmp/cnt/$a"; rm -f "$tmp"/cnt/*.bak
cntline="$(run "$tmp/cnt" --index "$idx" --dump | grep "^CARD${T}replication-lag-reads")"
if cmp -s "$tmp/cnt/$a" "$fx/$a"; then fail "decision-bullet counts: mutation not applied"
elif [[ "$cntline" == *"${T}ddia2:ch05:5${T}"* ]]; then pass; else fail "decision-bullet counts: want ddia2:ch05:5 got: $cntline"; fi

# same text, DIFFERENT cites: two distinct bullets (the hash covers the tags), so the count is 6, not 5
fresh cnt2
sed -i.bak '/^- Route/{p;s/ch05\.2/ch05.3/;}' "$tmp/cnt2/$a" && rm -f "$tmp"/cnt2/*.bak
cnt2line="$(run "$tmp/cnt2" --index "$idx" --dump | grep "^CARD${T}replication-lag-reads")"
if cmp -s "$tmp/cnt2/$a" "$fx/$a"; then fail "same-text-different-cites: mutation not applied"
elif [[ "$cnt2line" == *"${T}ddia2:ch05:6${T}"* ]]; then pass; else fail "same-text-different-cites: want ddia2:ch05:6 got: $cnt2line"; fi
# a near copy: the same card under a new id with one word added to every decision bullet
fresh ncopy; sed -E 's/^id: .*/id: copy-of-cache/;/^- /{/^- (Write-through|Read replicas|Materialized|Cache-aside)/!s/\. \[/ again. [/;}' "$tmp/ncopy/$b" > "$tmp/ncopy/copy-of-cache.md"
if cmp -s "$tmp/ncopy/copy-of-cache.md" "$tmp/ncopy/$b"; then fail "near-copy: mutation not applied"; fi
printf '# max-filler: 99\n# max-header-unbacked: 99\n' > "$tmp/ncopy/ratchet.tsv"
expect near-copy-card 'near copy of another card covers nothing' "$tmp/ncopy" --index "$idx"
fresh ncopy0; printf '# max-filler: 99\n' > "$tmp/ncopy0/ratchet.tsv"
accepts two-different-cards-are-not-near-copies "$tmp/ncopy0" --index "$idx"
# a superseded card and its named successor resemble each other by design: only THAT pair skips the near-copy check
ncsup() { # NAME TARGET: the near copy of $b, declaring superseded_by TARGET
  fresh "$1"; sed 's/^id: .*/id: copy-of-cache/;/^related: /s/.*/related:\nsuperseded_by: '"$2"'/;/^- /{/^- \(Write-through\|Read replicas\|Materialized\|Cache-aside\)/!s/\. \[/ again. [/;}' "$tmp/$1/$b" > "$tmp/$1/copy-of-cache.md"
  if ! grep -q "^superseded_by: $2" "$tmp/$1/copy-of-cache.md" || cmp -s "$tmp/$1/copy-of-cache.md" "$tmp/$1/$b"; then fail "$1: mutation not applied"; fi
  printf '# max-filler: 99\n# max-header-unbacked: 99\n' > "$tmp/$1/ratchet.tsv"; }
ncsup ncsup-pair cache-aside-invalidation
accepts near-copy-of-its-successor-is-exempt "$tmp/ncsup-pair" --index "$idx"
ncsup ncsup-third replication-lag-reads
expect near-copy-of-a-third-card-still-fails 'near copy of another card covers nothing' "$tmp/ncsup-third" --index "$idx"
ncsup ncsup-dangling no-such-card
expect superseded-by-missing-card-disables-nothing 'near copy of another card covers nothing' "$tmp/ncsup-dangling" --index "$idx"
expect superseded-by-missing-card-keeps-schema-finding 'broken superseded_by link no-such-card' "$tmp/ncsup-dangling" --index "$idx"

# related is reciprocal: A lists B => B lists A; a link to a missing card keeps only its broken-link finding
fresh recip-oneway; sed -i.bak 's/^related: .*/related: /' "$tmp/recip-oneway/$b" && rm -f "$tmp/recip-oneway/$b.bak"
if cmp -s "$tmp/recip-oneway/$b" "$fx/$b"; then fail "recip-oneway: mutation not applied"; fi
expect related-one-way-is-a-finding "related cache-aside-invalidation is one-way: card cache-aside-invalidation does not list replication-lag-reads back" "$tmp/recip-oneway" --index "$idx"
accepts related-reciprocal-is-ok "$fx" --index "$idx"
fresh recip-missing; sed -i.bak 's/^related: .*/&, no-such-card/' "$tmp/recip-missing/$a" && rm -f "$tmp/recip-missing/$a.bak"
if cmp -s "$tmp/recip-missing/$a" "$fx/$a"; then fail "recip-missing: mutation not applied"; fi
expect related-missing-card-keeps-broken-link "broken related link no-such-card" "$tmp/recip-missing" --index "$idx"
rm_out=$(run "$tmp/recip-missing" --index "$idx"); if grep -q 'one-way' <<<"$rm_out"; then fail "a missing-card link also produced the reciprocity finding"; else pass; fi
mkdir -p "$tmp/recipmut"; sed 's/if r in rel_of and hdr.get("id", "") not in rel_of\[r\]:/if False:/' "$lint" > "$tmp/recipmut/card-lint.py"
if cmp -s "$tmp/recipmut/card-lint.py" "$lint"; then fail "reciprocity mutation not applied"; elif mo=$(python3 -I -B "$tmp/recipmut/card-lint.py" "$tmp/recip-oneway" --index "$idx" 2>&1 || true); grep -q 'one-way' <<<"$mo"; then fail "reciprocity mutant not caught"; else pass; fi
if [ -n "${mo:-}" ]; then
  if ! python3 -I -B -c 'import sys;compile(open(sys.argv[1]).read(),sys.argv[1],"exec")' "$tmp/recipmut/card-lint.py" >/dev/null 2>&1; then fail "reciprocity mutant does not parse (a syntax error is not a caught mutant)"; mo=; fi
  if [ -n "${mo:-}" ] && ! grep -q "^card-lint ratchets: " <<<"$mo"; then fail "reciprocity mutant crashed before its summary line (a crash is not a rule break)"; mo=; fi
fi
[ -n "${mo:-}" ] && ! grep -q "one-way" <<<"$mo" && echo "MUTATION-RED: reciprocity-check-off"

wait
res="$(python3 -I -B - "$lint" "$Q" <<'PY'
import importlib.util, io, contextlib, sys
spec = importlib.util.spec_from_file_location("card_lint", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
ok = 0
for rec in open(sys.argv[2], encoding="utf-8").read().split("\n"):
    if not rec:
        continue
    kind, name, want, d, *args = rec.split("\x1f")[:-1]
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = m.main([d] + args)
    out = buf.getvalue().strip()
    good = {"neg": rc == 1 and want in out and "card-lint: " in out,
            "refuse": rc == 2 and want in out and "card-lint: " in out,
            "pos": rc == 0, "exact": rc == 0 and out == want}[kind]
    if good:
        ok += 1
    else:
        print("FAIL: %s: rc=%s want %r got: %s" % (name, rc, want, out[:200].replace("\n", " | ")))
print("PASS", ok)
PY
)"
okq="$(grep -c '^PASS' <<<"$res")"; okn="$(sed -n 's/^PASS //p' <<<"$res")"
ok=$(( ${okn:-0} + $(cat "$tmp"/res.* 2>/dev/null | grep -c "^P$") ))
bad=$(( $(grep -c '^FAIL' <<<"$res") + $(cat "$tmp"/res.* 2>/dev/null | grep -c "^F ") ))
grep '^FAIL' <<<"$res"; cat "$tmp"/res.* 2>/dev/null | grep "^F " | sed "s/^F /FAIL: /"
if [ "$bad" -ne 0 ] || [ "$okq" -eq 0 ]; then echo "$bad failed"; exit 1; fi
echo "$ok ok"
