#!/usr/bin/env bash
# host-vocabulary-selftest.sh — every rule of host-vocabulary.sh shown RED on a fixture where
# its property is false, each beside a GREEN control, the mutation applied-asserted.
# Hermetic (temp dir only), sequential, a few seconds. The last line is "N ok".
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
probe="$here/host-vocabulary.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/host-vocabulary-selftest.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
for v in $(compgen -e | grep '^VOCAB_' || true); do unset "$v"; done
pass=0 bad=0

# check <name> <want_rc> <must contain|-> <must NOT contain|-> <root> [env VAR=val ...]
check() {
  local name="$1" want="$2" has="$3" hasnt="$4" r="$5" out rc; shift 5
  out="$(env "$@" bash "$probe" "$r" 2>&1)"; rc=$?
  if [[ $rc -eq $want && ( "$has" == - || "$out" == *"$has"* ) && ( "$hasnt" == - || "$out" != *"$hasnt"* ) ]]; then
    pass=$((pass + 1))
  else
    bad=$((bad + 1)); echo "FAIL [$name]: rc=$rc want=$want has='$has' hasnt='$hasnt' got: $out"
  fi
}
# mk <name>: a green fixture root (7 exempt hits, 4 allowlist entries)
mk() {
  local r="$tmp/$1"; rm -rf "$r"; mkdir -p "$r/_shared/formats" "$r/agents" "$r/prod-x/references"
  cat >"$r/_shared/hosts.md" <<'H'
# hosts
## Vocabulary (neutral term -> Claude Code form -> Codex form)

| Neutral | Claude Code form | Codex form | Label |
|---|---|---|---|
| dispatch | Agent tool (`model`, `isolation`) | spawn | V |
| bg | the Agent tool's `run_in_background: true` | none | U |
| skill | Skill tool | skills | V |
| workflow | Workflow tool | none | U |
| switch | `/model` | /model | U |
| tiers | `haiku` `sonnet` `opus` | key | V |
| file | `CLAUDE.md` | AGENTS.md | V |
| fork | `fork` (a dispatch without a type) | none | U |

### Allowlist for the vocabulary probe

```vocab-allowlist
# comment
frontmatter: agents/*.md :: ^(model|tools):[[:space:]].*$
history: _shared/dispatch.md :: haiku measured 2 times more turns
quote: _shared/formats/change-plan.md :: \(sonnet, haiku, opus\) are accepted$|mapped through hosts\.md \(sonnet is the$
```

## Next
H
  printf '%s\n' '---' 'model: sonnet' 'tools: Read' '---' 'Read the file, then write a test. Dispatch a subagent.' >"$r/agents/a.md"
  printf '%s\n' '# skill' 'Read the file. Edit it. Write a note. Bash is fine in English. Write calls are atomic.' >"$r/prod-x/SKILL.md"
  printf '%s\n' 'haiku measured 2 times more turns' >"$r/_shared/dispatch.md"
  printf '%s\n' 'neutral text' >"$r/_shared/formats/f.md"
  printf '%s\n' 'Legacy names in' 'existing plans (sonnet, haiku, opus) are accepted' 'aliases, mapped through hosts.md (sonnet is the' 'Claude form)' >"$r/_shared/formats/change-plan.md"
  ln -s ../../_shared/dispatch.md "$r/prod-x/references/dispatch.md"
  echo "$r"
}
# mut <root> <file> <sed expr>; asserts the file changed
mut() {
  local f="$1/$2" before; before="$(cat "$f")"
  sed -i.bak "$3" "$f" && rm -f "$f.bak"
  if [[ "$(cat "$f")" == "$before" ]]; then bad=$((bad + 1)); echo "FAIL [mutation not applied]: $2 $3"; fi
}
# add <root> <file> <line>
add() { printf '%s\n' "$3" >>"$1/$2"; }

g=$(mk green)
check "control: green fixture, exact exempt count" 0 "ok -- 5 file(s), 7 exempt hit(s), 3 allowlist entries" "FAIL" "$g"
check "control: plain English read/edit/write/bash/'Write calls' not flagged" 0 - "tool-name" "$g"

r=$(mk agenttool); add "$r" prod-x/SKILL.md 'Use the Agent tool here.'
_b0=$bad
check "mutation: new Agent tool in a SKILL" 1 "prod-x/SKILL.md:3:Agent tool" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: new Agent tool in a SKILL"; fi

r=$(mk modelkey); add "$r" prod-x/SKILL.md 'model: opus'
_b0=$bad
check "mutation: model: opus outside the frontmatter" 1 "prod-x/SKILL.md:3:model:" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: model: opus outside the frontmatter"; fi
r=$(mk modelbody); add "$r" agents/a.md 'model: opus'
_b0=$bad
check "mutation: model: opus in the BODY of an agent (frontmatter scoping)" 1 "agents/a.md:6:model:" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: model: opus in the BODY of an agent (frontmatter scoping)"; fi

# repeated term on one line: the first is inside the entry's match, the second is not
r=$(mk twice); mut "$r" _shared/dispatch.md 's|$| and haiku again|'
_b0=$bad
check "mutation: second occurrence on a line, first exempt" 1 "_shared/dispatch.md:1:haiku" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: second occurrence on a line, first exempt"; fi
check "control: only the first occurrence is reported once" 1 "1 hit(s)" - "$r"

r=$(mk spanmiss); mut "$r" _shared/hosts.md 's|:: haiku measured 2 times more turns|:: measured 2 times more turns|'
_b0=$bad
check "mutation: entry matches line but not the term span" 1 "_shared/dispatch.md:1:haiku" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: entry matches line but not the term span"; fi

r=$(mk stale); mut "$r" _shared/hosts.md 's|:: haiku measured 2 times more turns|:: no such line anywhere|'
_b0=$bad
check "mutation: entry matching zero lines" 1 "exempts zero hits" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: entry matching zero lines"; fi
r=$(mk stale2); add "$r" _shared/formats/f.md 'neutral'; mut "$r" _shared/hosts.md 's|^history: .*|history: _shared/formats/f.md :: neutral|'
_b0=$bad
check "mutation: entry matches a line but exempts nothing" 1 "exempts zero hits" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: entry matches a line but exempts nothing"; fi

r=$(mk malformed); mut "$r" _shared/hosts.md 's|^history: .*|history _shared/x.md no separator|'
_b0=$bad
check "mutation: malformed entry" 1 "malformed allowlist line" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: malformed entry"; fi
r=$(mk badere); mut "$r" _shared/hosts.md 's|^history: .*|history: _shared/x.md :: (unclosed|'
_b0=$bad
check "mutation: invalid ERE in entry" 1 "malformed allowlist line" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: invalid ERE in entry"; fi
# an ERE grep accepts but the awk in use may reject: the probe must agree with THAT awk
r=$(mk awkere); mut "$r" _shared/hosts.md 's|^history: .*|history: _shared/dispatch.md :: +tools|'
if ERE='+tools' awk 'BEGIN { x = match("", ENVIRON["ERE"]) }' >/dev/null 2>&1; then
  check "control: awk accepts +tools, no malformed report" 1 "exempts zero hits" "malformed" "$r"
else
  _b0=$bad
  check "mutation: ERE grep accepts but this awk rejects" 1 "the awk in use rejects" - "$r"
  if (( bad == _b0 )); then echo "MUTATION-RED: ERE grep accepts but this awk rejects"; fi
fi
fk="$tmp/fakeawk"; mkdir -p "$fk"; printf '#!/bin/sh\nexit 2\n' >"$fk/awk"; chmod +x "$fk/awk"
_b0=$bad
check "mutation: awk exits non-zero -> FAIL, never ok" 1 "awk" "ok --" "$g" PATH="$fk:$PATH"
if (( bad == _b0 )); then echo "MUTATION-RED: awk exits non-zero -> FAIL, never ok"; fi

r=$(mk nosection); mut "$r" _shared/hosts.md 's|^## Vocabulary|## Something else|'
_b0=$bad
check "mutation: Vocabulary section removed" 1 "no '## Vocabulary' section" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: Vocabulary section removed"; fi
r=$(mk noblock); mut "$r" _shared/hosts.md 's|^```vocab-allowlist|```text|'
_b0=$bad
check "mutation: allowlist block removed" 1 "no \`\`\`vocab-allowlist block" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: allowlist block removed"; fi

r=$(mk toolname); add "$r" prod-x/SKILL.md 'Call the Read tool now.'
_b0=$bad
check "mutation: tool-name use (the Read tool)" 1 "prod-x/SKILL.md:3:tool-name" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: tool-name use (the Read tool)"; fi
r=$(mk toolbt); add "$r" prod-x/SKILL.md 'Use the `Bash` tool to run it.'
_b0=$bad
check "mutation: tool-name use (backticked Bash tool)" 1 "prod-x/SKILL.md:3:tool-name" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: tool-name use (backticked Bash tool)"; fi
r=$(mk toolgrep); add "$r" prod-x/SKILL.md 'Use the Grep tool, the Glob tool, or Agent(x).'
_b0=$bad
check "mutation: Grep tool / Glob tool / Agent( call form" 1 "prod-x/SKILL.md:3:tool-name" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: Grep tool / Glob tool / Agent( call form"; fi

r=$(mk evade); printf '%s\n' 'the `Agent` tool' 'the **Skill** tool' 'AGENT TOOL' 'agent tool' 'pick Opus or Sonnet or Haiku' >>"$r/prod-x/SKILL.md"
for ln in 3 4 5 6; do check "evasion: markdown/case variant at line $ln" 1 "prod-x/SKILL.md:$ln:" - "$r"; done
check "evasion: capitalised Opus/Sonnet/Haiku" 1 "prod-x/SKILL.md:7:opus" - "$r"

r=$(mk scope); mkdir -p "$r/_shared/sub" "$r/prod-new/modules"
add "$r" _shared/sub/deep.md 'TodoWrite'; add "$r" prod-x/extra.md 'subagent_type'; add "$r" prod-new/modules/m.md 'Agent tool'
check "scope: _shared recursive" 1 "_shared/sub/deep.md:1:TodoWrite" "modules" "$r"
check "scope: any *.md under prod-*/" 1 "prod-x/extra.md:1:subagent_type" "modules" "$r"

r=$(mk filekind); add "$r" _shared/gen.md 'Agent tool, Skill tool'; add "$r" _shared/hosts.md 'file: _shared/gen.md :: .'
sed -i.bak 's|^file: _shared/gen.md :: \.$||' "$r/_shared/hosts.md"; rm -f "$r/_shared/hosts.md.bak"
check "control: gen.md hit without a file entry is RED" 1 "_shared/gen.md:1:Agent tool" - "$r"
mut "$r" _shared/hosts.md 's|^history: .*|file: _shared/gen.md :: .|'
check "file kind: exact path exempts the file's hits" 1 "dispatch.md:1:haiku" "gen.md" "$r"
r=$(mk filezero); mut "$r" _shared/hosts.md 's|^history: .*|file: _shared/f.md :: .|'
check "file kind: zero hits is stale" 1 "exempts zero hits" - "$r"
r=$(mk fileglob); mut "$r" _shared/hosts.md 's|^history: .*|file: _shared/*.md :: .|'
check "file kind: a glob is malformed" 1 "a file entry needs an exact path" - "$r"

r=$(mk delrow); mut "$r" _shared/hosts.md '/^| bg |/d'; add "$r" prod-x/SKILL.md 'run it with run_in_background'
_b0=$bad
check "mutation: deleted table row, term still used -> RED (floor)" 1 "prod-x/SKILL.md:3:run_in_background" "ok --" "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: deleted table row, term still used -> RED (floor)"; fi
_b0=$bad
check "mutation: deleted table row is reported as such" 1 "'run_in_background' is no longer in the Vocabulary table" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: deleted table row is reported as such"; fi
r=$(mk deltable); mut "$r" _shared/hosts.md '/^| /d'; add "$r" prod-x/SKILL.md 'the Agent tool'
_b0=$bad
check "mutation: deleted table -> RED, floor still enforces" 1 "prod-x/SKILL.md:3:Agent tool" "ok --" "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: deleted table -> RED, floor still enforces"; fi
r=$(mk barecell); mut "$r" _shared/hosts.md 's#^| file | `CLAUDE.md`#| z | bare words here | x | U |\n| file | `CLAUDE.md`#'
_b0=$bad
check "mutation: bare Claude-column cell" 1 "neither backticked nor an 'X tool' phrase" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: bare Claude-column cell"; fi

r=$(mk fp); printf '%s\n' 'see internal/model/user.go' 'call w.Write(p) here' 'a workflow tool such as Temporal' 'use the /model command' >>"$r/prod-x/SKILL.md"
check "false-hit control: path/method/lowercase workflow -> only the real /model" 1 "SKILL.md:6:/model" "SKILL.md:3:" "$r"
check "false-hit control: w.Write( and workflow tool not flagged" 1 - "SKILL.md:4:" "$r"
check "false-hit control: lowercase workflow tool not flagged" 1 - "SKILL.md:5:" "$r"
r=$(mk bnd); printf '%s\n' 'x (/model) y' 'say "/model" now' 'x=Agent(1)' 'y (Agent(2))' 'z w.Write(p)' 'pkg internal/model/x' >>"$r/prod-x/SKILL.md"
for ln in 3 4 5 6; do check "boundary: non-word char before is a hit (line $ln)" 1 "SKILL.md:$ln:" - "$r"; done
check "boundary: w.Write( not a hit" 1 - "SKILL.md:7:" "$r"
check "boundary: internal/model/ not a hit" 1 - "SKILL.md:8:" "$r"
r=$(mk forkrow); add "$r" prod-x/SKILL.md 'a `fork` of the session'
check "fork (backticked) is enforced" 1 "SKILL.md:3:fork" - "$r"
r=$(mk floordrift); mut "$r" _shared/hosts.md 's#^| file | `CLAUDE.md`#| z | `Brandnew` | x | U |\n| file | `CLAUDE.md`#'
_b0=$bad
check "mutation: table term not in FLOOR -> FAIL (floor drift)" 1 "'Brandnew', which is not in FLOOR" - "$r"
if (( bad == _b0 )); then echo "MUTATION-RED: table term not in FLOOR -> FAIL (floor drift)"; fi
r=$(mk wf); printf '%s\n' 'the Workflow tool' 'the `workflow` tool' >>"$r/prod-x/SKILL.md"
check "Workflow tool capitalised is a hit" 1 "SKILL.md:3:Workflow tool" - "$r"
check "Workflow tool backticked is a hit" 1 "SKILL.md:4:Workflow tool" - "$r"

r=$(mk newrow); add "$r" prod-x/SKILL.md 'run TodoNew now'
check "control: not yet a table term" 0 "ok --" - "$r"
mut "$r" _shared/hosts.md 's#^| file | `CLAUDE.md`#| z | `TodoNew` | x | U |\n| file | `CLAUDE.md`#'
check "new table row enforced automatically" 1 "prod-x/SKILL.md:3:TodoNew" - "$r"

r=$(mk filter)
add "$r" prod-x/SKILL.md 'Claude Code'; add "$r" _shared/formats/f.md 'subagent_type'
out="$(bash "$probe" --only 'prod-*' "$r" 2>&1)"
if [[ "$out" == *"prod-x/SKILL.md:3:Claude Code"* && "$out" != *"f.md"* && "$out" == *"FILTERED"* ]]; then pass=$((pass+1)); else bad=$((bad+1)); echo "FAIL [--only filters and says so]: $out"; fi
r2=$(mk filtok); out="$(bash "$probe" --only 'prod-*' "$r2" 2>&1)"
if [[ "$out" == *"ok"* && "$out" == *"NOT a full scan"* ]]; then pass=$((pass+1)); else bad=$((bad+1)); echo "FAIL [filtered ok says NOT a full scan]: $out"; fi
check "VOCAB_FILTER in the env FAILS (never narrows the gate)" 2 "use --only" "ok --" "$r" VOCAB_FILTER='prod-*'
check "unknown VOCAB_* env var exits 2" 2 "no VOCAB_* environment variable is read" - "$g" VOCAB_BOGUS=1
# mutant: honour the env again -> the env-var case above must go RED
mp="$tmp/honour.sh"; sed 's|die2 "VOCAB_FILTER is no longer supported; use --only <glob>"|only="${VOCAB_FILTER}"; continue|' "$probe" >"$mp"
if cmp -s "$mp" "$probe"; then bad=$((bad+1)); echo "FAIL [mutation not applied]: honour env"; else
  out="$(VOCAB_FILTER='prod-*' bash "$mp" "$r" 2>&1)"; rc=$?
  if [[ $rc -ne 2 ]]; then pass=$((pass+1)); else bad=$((bad+1)); echo "FAIL [mutant honouring VOCAB_FILTER survived]"; fi
fi
check "bad usage exits 2" 2 "not a directory" - "$tmp/does-not-exist"

# a hit in dispatch.md reached through the symlinked references/ copy is reported once
r=$(mk symlink); add "$r" _shared/dispatch.md 'a TodoWrite call'
out="$(bash "$probe" "$r" 2>&1)"; n=$(printf '%s\n' "$out" | grep -c ':TodoWrite$')
if [[ $n -eq 1 && "$out" == *"_shared/dispatch.md:2:TodoWrite"* && "$out" != *references* ]]; then pass=$((pass+1)); else bad=$((bad+1)); echo "FAIL [symlink double report]: n=$n $out"; fi

real="$(cd "$here/../.." && pwd)"
check "control: the real tree is green" 0 "ok --" "FAIL" "$real"

# ---- the file list: a lister that dies half way must never be scanned and reported ok; N is the number the tree really has ----
mkdir -p "$tmp/stub"
cat >"$tmp/stub/find" <<'STUB'
#!/bin/bash
# a find that dies of SIGPIPE after its first line: what a lister killed under load looks like
/usr/bin/find "$@" | { IFS= read -r l && printf '%s\n' "$l"; }
exit 141
STUB
chmod +x "$tmp/stub/find"
check "list: a lister that exits 141 half way is REFUSED (rc 2), never scanned" 2 "refusing -- the file lister failed" "ok --" "$g" "PATH=$tmp/stub:$PATH"
# the count the probe prints equals an independent count of the real tree (find + awk, none of the probe's code)
want_n=$(cd "$real" && find . -type f -name '*.md' | awk '
  /^\.\/prod-new\/modules\// { next }
  /^\.\/prod-[^\/]*\// { n++; next }
  /^\.\/agents\/[^\/]*\.md$/ { n++; next }
  /^\.\/_shared\// && $0 != "./_shared/hosts.md" { n++ }
  END { print n + 0 }')
check "list: N scanned equals the independent count of the tree ($want_n)" 0 "ok -- $want_n file(s)" "FAIL" "$real"
# ---- a SORT THAT ABORTS is a failure, not an empty or partial term list (the Rust coreutils sort panics, rc 134, when it cannot start a thread under a low pids limit)
mkdir -p "$tmp/sortstub/empty" "$tmp/sortstub/partial"
printf '#!/bin/bash\nexit 134\n' > "$tmp/sortstub/empty/sort"
printf '#!/bin/bash\nIFS= read -r l; printf "%%s\\n" "$l"; exit 134\n' > "$tmp/sortstub/partial/sort"
chmod +x "$tmp"/sortstub/*/sort
for mode in empty partial; do
  check "sort abort ($mode output): the probe REFUSES (rc 2) and says why" 2 "sort aborted (rc 134): the container's pids limit is probably too low" "ok --" "$g" "PATH=$tmp/sortstub/$mode:$PATH"
done
# mutation: with the status check made a no-op the abort is no longer NAMED (the other refusals downstream only say the list failed)
mutp="$tmp/probe-mut.sh"; sed 's/^chk_sort() {.*$/chk_sort() { :; }/' "$probe" > "$mutp"
if ! cmp -s "$mutp" "$probe"; then
  mout=$(env "PATH=$tmp/sortstub/empty:$PATH" bash "$mutp" "$g" 2>&1)
  if [[ "$mout" != *"sort aborted (rc 134)"* ]]; then pass=$((pass + 1)); else bad=$((bad + 1)); echo "FAIL [mutation: chk_sort no-op still names the abort]"; fi
else bad=$((bad + 1)); echo "FAIL [mutation not applied: chk_sort]"; fi

echo "$pass ok, $bad failed"
[[ $bad -eq 0 ]]
