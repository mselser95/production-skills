#!/usr/bin/env bash
# install-hosts-smoke-selftest.sh -- hermetic install SMOKE for install.sh --host claude|codex|both.
# Complements install-hosts-selftest.sh (behaviour, mini tree) and install-hosts-mutations-selftest.sh.
# SPLIT: the CONTROL installs the FULL real tree (a git-initialised copy of the repo: .githooks, the 111
# references/ symlinks) and proves the REAL tree; the 12 MUTANTS run on a MINI tree (real agents, eleven
# one-line skills, mirror pairs, .githooks) and prove the CHECKS, one host each. Checks: the literal layout; every generated agents/*.toml against the
# documented Codex schema (learn.chatgpt.com config reference: name, description,
# developer_instructions required; model* a string/number, features.* a boolean or table,
# skills.config an array of {path: string, enabled: boolean}, skills.include_instructions a
# boolean; every other key fails); name == source agent; developer_instructions == agent body +
# the Codex restriction footer; a second install is byte-identical; --verify is 0 after install
# and non-zero after tampering; and NOTHING is written outside the temp homes. The installer runs
# with HOME, a REAL_HOME canary and TMPDIR each pointed at a private empty directory of THIS run
# (watched, must stay empty) and the source copy is snapshotted too: that is the RUNTIME coverage. The
# shared /tmp and the invoker's real $HOME are NOT watched at run time (parallel suites create entries
# there: a name snapshot races); they are covered STATICALLY: every literal /tmp in install.sh must be
# the form ${TMPDIR:-/tmp} (that form is removed from each line BEFORE grepping, so a second, bare
# /tmp on the same line still fails), and getent, passwd, getpwuid, /home/, /Users/, ~name, $USER and
# $LOGNAME must not appear at all. This is a TEXT scan only: a real-home write via ~user, pwd or a
# hard-coded path is caught only as text (the leak-* static mutants prove the scan, not a runtime
# watch); the runtime REAL_HOME canary covers only a write made THROUGH that variable.
# INTENDED side effect, the only write allowed outside the homes: install.sh sets
# `git config core.hooksPath .githooks` in the SOURCE checkout (install.sh "Wire the repo's own
# hooks"); the check demands exactly that one added config entry in the copy's .git/config.
# Symlinked source skill dir: refused before any write, the link target untouched (symcase).
# Each check has a mutant (a COPY of install.sh, never the real one): a mutant must turn AT LEAST
# its named check RED (other checks may follow from the same break), beside a green control.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/install-smoke.XXXXXX")" || exit 1
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
python3 -I -c 'import tomllib' 2>/dev/null || { echo "python3 >= 3.11 (tomllib) required" >&2; exit 1; }
ok=0; bad=0
pass() { ok=$((ok+1)); }
fail() { bad=$((bad+1)); echo "FAIL: $*" >&2; }
SKILLS="prod-bootstrap prod-curate prod-implement prod-incident prod-new prod-ops prod-review prod-spec prod-test-synth prod-architect prod-db-expert"
AGENTS="prod-acceptance-author prod-implementer prod-mechanic prod-scout prod-validator"

PYH="$T/h.py"
cat > "$PYH" <<'PY'
import sys, os, tomllib
cmd, cfg = sys.argv[1], sys.argv[2]
SKILLS = sys.argv[3].split(); AGENTS = sys.argv[4].split(); src = sys.argv[5] if len(sys.argv) > 5 else ""
def lay(ext):
    want_top = {"agents", "skills", "prod-skills.manifest"}
    got_top = set(os.listdir(cfg))
    if got_top != want_top: return "top %s != %s" % (sorted(got_top), sorted(want_top))
    if set(os.listdir(cfg + "/agents")) != {a + ext for a in AGENTS}: return "agents %s" % sorted(os.listdir(cfg + "/agents"))
    if set(os.listdir(cfg + "/skills")) != set(SKILLS): return "skills %s" % sorted(os.listdir(cfg + "/skills"))
    for s in SKILLS:
        if not os.path.isfile("%s/skills/%s/SKILL.md" % (cfg, s)): return "no SKILL.md in " + s
    return ""
def split(path):
    t = open(path, encoding="utf-8").read().split("\n")
    assert t[0] == "---"; i = t.index("---", 1)
    name = [l[5:].strip() for l in t[1:i] if l.startswith("name:")][0]
    return name, "\n".join(t[i + 1:]).rstrip("\n")
def toml():
    for a in AGENTS:
        try: d = tomllib.loads(open("%s/agents/%s.toml" % (cfg, a), "rb").read().decode("utf-8"))
        except Exception as e: return "%s: parse %s" % (a, e)
        for k in ("name", "description", "developer_instructions"):
            if not isinstance(d.get(k), str) or not d[k]: return "%s: missing/bad %s" % (a, k)
        for k, v in d.items():
            if k in ("name", "description", "developer_instructions") or k == "model":
                if not isinstance(v, str): return "%s: %s not a string" % (a, k)
            elif k.startswith("model"):
                if isinstance(v, bool) or not isinstance(v, (str, int, float)): return "%s: %s not a string/number" % (a, k)
            elif k == "features":
                if not isinstance(v, dict): return "%s: features not a table" % a
                for fk, fv in v.items():
                    if not isinstance(fv, (bool, dict)): return "%s: bad type features.%s" % (a, fk)
            elif k == "skills":
                if not isinstance(v, dict): return "%s: skills not a table" % a
                for sk, sv in v.items():
                    if sk == "include_instructions" and isinstance(sv, bool): continue
                    if sk == "config" and isinstance(sv, list) and all(
                            isinstance(e, dict) and set(e) <= {"path", "enabled"} and isinstance(e.get("path"), str)
                            and isinstance(e.get("enabled", True), bool) for e in sv): continue
                    return "%s: unknown or mistyped skills.%s" % (a, sk)
            else: return "%s: unknown key %s" % (a, k)
        name, body = split("%s/agents/%s.md" % (src, a))
        if d["name"] != name: return "%s: name %r != source %r" % (a, d["name"], name)
        pre = body + "\n\n## Host restrictions (Codex)\n"
        if not d["developer_instructions"].startswith(pre) or len(d["developer_instructions"]) == len(pre):
            return "%s: developer_instructions != body + footer" % a
    return ""
r = lay(".toml" if cmd == "layout-codex" else ".md") if cmd.startswith("layout") else toml()
if r: print(r); sys.exit(1)
PY
hp() { python3 -I "$PYH" "$1" "$2" "$SKILLS" "$AGENTS" "${3:-}"; }
snap() { python3 -I -c 'import os,sys,hashlib,stat
r=sys.argv[1]; out=[]
for d,ds,fs in os.walk(r):
    for n in ds+fs:
        p=os.path.join(d,n); st=os.lstat(p); rel=os.path.relpath(p,r)
        h=hashlib.sha256(open(p,"rb").read()).hexdigest() if stat.S_ISREG(st.st_mode) else "-"
        out.append("%04o %s %s" % (st.st_mode&0o7777,h,rel))
print("\n".join(sorted(out)))' "$1"; }

# mksrc <dir>: a copy of the FULL tree (everything but .git and .wt, working-tree state, 111 references/
# symlinks included), copied once into BASE and `git init`-ed so .git exists beside .githooks and
# core.hooksPath is unset (a worktree's .git file cannot be cloned from inside a container). install.sh
# is then the working-tree one, which a mutant may replace. The copy is the source the installer runs from.
mksrc() { mkdir -p "$1"   # one tar|tar straight into the target: no second 6000-file copy
  tar -C "$root" --exclude=./.git --exclude=./.wt -cf - . | tar -C "$1" -xf - || { echo "cannot copy the tree" >&2; exit 1; }
  git init -q "$1" || { echo "git init failed" >&2; exit 1; }
  [[ -d "$1/.githooks" ]] || { echo "tree has no .githooks" >&2; exit 1; }
  cp "$root/install.sh" "$1/install.sh"; }
# mksrc_mini <dir>: for the MUTANTS: the real five agents, eleven one-line skills (prod-ops and prod-spec
# carry a references/ symlink each, prod-architect and prod-db-expert two), the mirror pairs the installer checks, a .githooks dir and a
# `git init`, so one install is ~100 forks and the hooksPath check still applies.
MIRRORS="$(sed -n '/^mirrors=(/,/^)/p' "$root/install.sh" | grep -oE '^  "[^"]+"' | tr -d ' "')"
[[ "$(printf '%s\n' "$MIRRORS" | wc -l | tr -d ' ')" -ge 15 ]] || { echo "could not extract the mirror list" >&2; exit 1; }
mksrc_mini() { local d="$1" k m f; mkdir -p "$d/_shared/probes" "$d/.githooks"; cp -R "$root/agents" "$d/agents"; cp "$root/install.sh" "$d/install.sh"
  echo hook > "$d/.githooks/pre-commit"; echo "shared doc" > "$d/_shared/doc.md"; echo "shared probe" > "$d/_shared/probes/p.sh"
  for k in $SKILLS; do mkdir -p "$d/$k"; echo "skill $k" > "$d/$k/SKILL.md"; done
  for k in prod-ops prod-spec; do mkdir -p "$d/$k/references/probes"
    ln -s ../../_shared/doc.md "$d/$k/references/doc.md"; ln -s ../../../_shared/probes/p.sh "$d/$k/references/probes/p.sh"; done
  echo "shared preamble" > "$d/_shared/preamble.md"; echo "shared owners" > "$d/_shared/working-with-owners.md"
  for k in prod-architect prod-db-expert; do mkdir -p "$d/$k/references"   # like the real ones: references/ holds LINKS into _shared
    for f in preamble working-with-owners; do ln -s "../../_shared/$f.md" "$d/$k/references/$f.md"; done; done
  for m in $MIRRORS; do for f in "${m%%:*}" "${m##*:}"; do mkdir -p "$d/$(dirname "$f")"; echo "mirror ${m##*:}" > "$d/$f"; done; done
  git init -q "$d"; }
inst() { # inst <src> <work> args...
  local s="$1" w="$2"; shift 2
  env HOME="$w/home" REAL_HOME="$w/realhome" TMPDIR="$w/tmp" CLAUDE_CONFIG_DIR="$w/claude" CODEX_HOME="$w/codex" bash "$s/install.sh" "$@" </dev/null >"$w/out" 2>"$w/err"; }
# the watched view: everything under the work dir except the two host homes and the logs
# (so HOME, REAL_HOME, TMPDIR and guard must stay exactly as they were)
outer() { snap "$1" | awk '{ if ($3 ~ /^(claude|codex|out|err|py\.out)(\/|$)/) next; print }'; }
srcsnap() { snap "$1" | awk '$3 != ".git/config"'; }
gcfg() { git -C "$1" config --list 2>/dev/null | sort; }
# static_check <install.sh>: no hard-wired shared location (a write there would dodge the runtime canaries)
static_check() { ! grep -nE 'getent|passwd|getpwuid|/home/|/Users/|~[A-Za-z$]|\$\{?(USER|LOGNAME)' "$1" >/dev/null \
  && ! sed 's|\${TMPDIR:-/tmp}||g' "$1" | grep -n '/tmp' >/dev/null; }

# suite <src> <tag> [hosts]: every check; failed check ids land in FAILED
suite() {
  local S="$1" tag="$2" hosts="${3:-claude codex both}" checks="${4:-all}" host W ids="" rc
  static_check "$S/install.sh" || ids="$ids static"
  for host in $hosts; do
    W="$T/$tag-$host"; mkdir -p "$W/home" "$W/realhome" "$W/tmp" "$W/claude" "$W/codex" "$W/guard"; echo sentinel > "$W/guard/s"
    local g0 g1 s0 t0 t1 f c0
    g0="$(outer "$W")"; s0="$(srcsnap "$S")"; c0="$(gcfg "$S")"
    inst "$S" "$W" --host "$host"; rc=$?
    [[ $rc == 0 ]] || ids="$ids install-$host"
    g1="$(outer "$W")"
    [[ "$g0" == "$g1" && "$s0" == "$(srcsnap "$S")" ]] || ids="$ids outside-$host"
    # the source's git config: exactly +core.hookspath=.githooks
    [[ "$(gcfg "$S" | sort -u)" == "$(printf '%s\ncore.hookspath=.githooks\n' "$c0" | grep -v '^$' | sort -u)" ]] || ids="$ids outside-$host"
    [[ "$(git -C "$S" config --get core.hooksPath)" == .githooks ]] || ids="$ids hooks-$host"
    case "$host" in
      claude) { hp layout-claude "$W/claude" && [[ -z "$(ls -A "$W/codex")" ]]; } >/dev/null || ids="$ids layout-$host" ;;
      codex)  { hp layout-codex "$W/codex" && [[ -z "$(ls -A "$W/claude")" ]]; } >/dev/null || ids="$ids layout-$host" ;;
      both)   { hp layout-claude "$W/claude" && hp layout-codex "$W/codex"; } >/dev/null || ids="$ids layout-$host" ;;
    esac
    if [[ $host != claude ]]; then
      hp toml "$W/codex" "$S" >"$W/py.out" 2>&1 || ids="$ids toml-$host"
      case "$(cat "$W/py.out")" in *"unknown key"*|*"unknown or mistyped skills"*) ids="$ids toml-schema-$host" ;; esac
    fi
    if [[ $checks == idem || ( $checks == all && $host == both ) ]]; then   # control: the --host both run installs both homes twice   # a mutant skips the second install unless it targets idempotence
      t0="$(snap "$W/claude"; snap "$W/codex")"
      inst "$S" "$W" --host "$host"; rc=$?
      t1="$(snap "$W/claude"; snap "$W/codex")"
      [[ $rc == 0 && "$t0" == "$t1" ]] || ids="$ids idem-$host"
    fi
    [[ $checks == fast ]] && continue            # a mutant not aimed at verify/tamper stops here
    inst "$S" "$W" --verify --host "$host" || ids="$ids verify-$host"
    if [[ $host == codex ]]; then f="$W/codex/skills/prod-ops/SKILL.md"; else f="$W/claude/skills/prod-ops/SKILL.md"; fi
    [[ -f "$f" ]] || { ids="$ids tamper-$host"; continue; }
    chmod u+w "$f"; echo tamper >> "$f"
    inst "$S" "$W" --verify --host "$host" && ids="$ids tamper-$host"
  done
  FAILED="$ids"
}
# symcase <mini src> <tag> [dir|file|agent]: a SYMLINK in the source, to a canary outside it. dir: a whole skill dir
# (canary holds references/ and a file); file: prod-ops/notes.md inside a skill; agent: agents/prod-scout.md.
# The install must exit non-zero on both hosts, install nothing (no manifest), and leave the canary (tree,
# bytes, modes, own mode) untouched: the old code followed a dir link with rm -rf references and chmod -R a-w.
# FAILED=sym on any miss.
pymode() { python3 -I -c 'import os,sys;print(oct(os.stat(sys.argv[1]).st_mode&0o7777))' "$1"; }
symcase() {
  local S2="$T/sym-$2-src" W h rc b0 b1 m0 kind="${3:-dir}"
  cp -R "$1" "$S2"
  W="$T/sym-$2"; mkdir -p "$W/canary/references" "$W/home" "$W/realhome" "$W/tmp" "$W/claude" "$W/codex"
  echo ref > "$W/canary/references/r.md"; echo f > "$W/canary/SKILL.md"; chmod 755 "$W/canary"
  case "$kind" in
    dir)   rm -rf "$S2/prod-ops"; ln -s "$W/canary" "$S2/prod-ops" ;;
    file)  ln -s "$W/canary/SKILL.md" "$S2/prod-ops/notes.md" ;;
    agent) rm -f "$S2/agents/prod-scout.md"; ln -s "$W/canary/SKILL.md" "$S2/agents/prod-scout.md" ;;
  esac
  b0="$(snap "$W/canary")"; m0="$(pymode "$W/canary")"; FAILED=""
  for h in claude codex; do
    inst "$S2" "$W" --host "$h"; rc=$?
    b1="$(snap "$W/canary")"
    [[ $rc != 0 && "$b0" == "$b1" && "$m0" == "$(pymode "$W/canary")" && ! -e "$W/$h/prod-skills.manifest" && ! -e "$W/$h/skills/prod-ops" && ! -e "$W/$h/agents/prod-scout.md" && ! -e "$W/$h/agents/prod-scout.toml" ]] || FAILED="sym"
  done
}
has() { case " $FAILED " in *" $1 "*) return 0 ;; esac; return 1; }

# CONTROL: the FULL tree for --host both (layout, schema, second install, verify, tamper); the single-host
# claude / codex runs (the other home must stay empty) use the MINI tree.
# Wall time: the cases touch disjoint temp dirs (every case has its own src copy and work dir), so they run in a
# bounded pool (SELFTEST_JOBS, default 8; bash 3.2: no wait -n, the OLDEST pid is waited on). Each case runs in a
# subshell with its own counters and logs; stdout/stderr and counts are merged in submission order at the end.
JOBS="${SELFTEST_JOBS:-8}"; PMN=0; PMPIDS=""
pm_throttle() { local n; set -- $PMPIDS; n=$#
  while [[ $n -ge $JOBS ]]; do wait "$1"; shift; n=$#; done; PMPIDS="$*"; }
pm() { [[ -z "${SMOKE_NESTED:-}" ]] || return 0; local n=$((PMN+1)); PMN=$n; pm_throttle
  ( ok=0; bad=0; "$@"; echo "$ok $bad" > "$T/pm.$n.cnt" ) >"$T/pm.$n.out" 2>"$T/pm.$n.err" &
  PMPIDS="$PMPIDS $!"; }
pm_collect() { local i o b; wait; for ((i=1; i<=PMN; i++)); do
    cat "$T/pm.$i.out"; cat "$T/pm.$i.err" >&2
    if [[ -f "$T/pm.$i.cnt" ]]; then read -r o b < "$T/pm.$i.cnt"; ok=$((ok+o)); bad=$((bad+b)); else fail "case $i died without a result"; fi
  done; }
# TEST-ONLY hooks (the nested regression cases set them): SMOKE_INJECT_CTLMINI_CRASH / SMOKE_INJECT_CTLFULL_CRASH
# kill that control worker at its start; SMOKE_NESTED=1 runs only the controls (no pool, no regression cases).
# A worker's result is its file, written LAST: a missing file or a non-zero rc is "died", never "no failures".
ctl_mini() { [[ -z "${SMOKE_INJECT_CTLMINI_CRASH:-}" ]] || exit 7
  local cm="$T/ctl-mini"; mksrc_mini "$cm"; suite "$cm" ctl-mini "claude codex"; echo "$FAILED" > "$T/ctl-mini.failed"; }
ctl_full() { [[ -z "${SMOKE_INJECT_CTLFULL_CRASH:-}" ]] || exit 7
  local control="$T/ctl-src"; mksrc "$control"; suite "$control" ctl-full both; echo "$FAILED" > "$T/ctl-full.failed"; }
# crashcase <which>: a nested run of THIS suite with that control worker killed must end non-zero, with its FAIL line
crashcase() { local w="$1" v out rc; case "$w" in mini) v=SMOKE_INJECT_CTLMINI_CRASH ;; *) v=SMOKE_INJECT_CTLFULL_CRASH ;; esac
  out="$(env SMOKE_NESTED=1 "$v=1" bash "${BASH_SOURCE[0]}" 2>&1)"; rc=$?
  if [[ $rc != 0 && "$out" == *"FAIL: ctl-$w died"* ]]; then pass; echo "crashed ctl-$w worker: suite ends rc $rc with a FAIL line"
  else fail "crashed ctl-$w worker not caught (rc $rc)"; fi; }

# mutate <id> <check ids that must go RED> <host> <old> <new> [<old2> <new2>]: replace the FIRST occurrence of
# <old> in a copy of install.sh (plain text, exactly one must exist) and run the suite on that host
mutate() {
  local id="$1" want="$2" hosts="$3" d="$T/m-$1-src" w miss=""
  mksrc_mini "$d"
  MOLD="$4" MNEW="$5" MOLD2="${6:-}" MNEW2="${7:-}" python3 -I - "$d/install.sh" <<'PY' || { fail "mutant $id did not apply (old text not found exactly once)"; return; }
import sys, os
p = sys.argv[1]; s = open(p).read(); o, n = os.environ["MOLD"], os.environ["MNEW"]
if s.count(o) != 1: sys.exit(1)
s = s.replace(o, n); o2 = os.environ["MOLD2"]
if o2:
    if s.count(o2) != 1: sys.exit(1)
    s = s.replace(o2, os.environ["MNEW2"])
open(p, "w").write(s)
PY
  cmp -s "$d/install.sh" "$root/install.sh" && { fail "mutant $id identical to install.sh"; return; }
  if [[ -n "${SYMRUN:-}" ]]; then symcase "$d" "$id" "$SYMRUN"; else suite "$d" "$id" "$hosts" "$(case $want in idem-*) echo idem ;; tamper-*|verify-*) echo all ;; *) echo fast ;; esac)"; fi
  for w in $want; do has "$w" || miss="$miss $w"; done
  if [[ -z "$miss" ]]; then pass; echo "mutant $id: RED on [$FAILED]"; else fail "mutant $id: wanted RED on [$want], got [$FAILED]"; fi
  if [[ -z "$miss" ]]; then echo "MUTATION-RED: $id"; fi
}
NOCHK='toml_check_all "$work/chk"; rc=$?'
NOCHK_NEW='rc=0'
NAMEL='printf '"'"'name = "%s"\n'"'"' "$name"'
pm mutate drop-instr "toml-codex" codex 'printf '"'"'developer_instructions = "%s"\n'"'"' "$(printf '"'"'%s'"'"' "$instr" | toml_esc)"' ':' "$NOCHK" "$NOCHK_NEW"
pm mutate unknown-key "toml-schema-codex" codex "$NAMEL" 'printf '"'"'name = "%s"\nbogus_key = "x"\n'"'"' "$name"' "$NOCHK" "$NOCHK_NEW"
pm mutate instr-differs "toml-codex" codex "\"\$(printf '%s' \"\$instr\" | toml_esc)\"" '"$(printf '"'"'X%s'"'"' "$instr" | toml_esc)"' "$NOCHK" "$NOCHK_NEW"
pm mutate name-differs "toml-codex" codex "$NAMEL" 'printf '"'"'name = "x-%s"\n'"'"' "$name"' "$NOCHK" "$NOCHK_NEW"
pm mutate non-idempotent "idem-codex" codex "$NAMEL" 'printf '"'"'# %s\nname = "%s"\n'"'"' "$RANDOM$RANDOM" "$name"'
pm mutate verify-always-ok "tamper-claude" claude 'if [[ "$mode" == --verify || "$mode" == --diff ]]; then' 'if [[ "$mode" == --verify || "$mode" == --diff ]]; then exit 0'
pm mutate outside-write "outside-claude" claude 'usage() {' 'echo leak > "$HOME/../leak.txt"
usage() {'
pm mutate stray-entry "layout-claude" claude 'usage() {' 'mkdir -p "$CLAUDE_CONFIG_DIR"; touch "$CLAUDE_CONFIG_DIR/stray"
usage() {'

HOOKL='echo "hooks: core.hooksPath set to .githooks (mirrors now sync on commit)"'
pm mutate leak-real-home "outside-claude static" claude 'usage() {' 'echo leak > "$REAL_HOME/leak.txt"
_never() { echo leak > "$(getent passwd | cut -d: -f6 | head -1)/leak.txt"; }
usage() {'
pm mutate leak-tmp "static" claude 'usage() {' '_never() { echo leak > /tmp/smoke-leak; }
usage() {'
pm mutate leak-tmp-mixed "static" claude 'usage() {' '_never() { cp "${TMPDIR:-/tmp}/a" /tmp/b; }
usage() {'
pm mutate leak-tilde-user "static" claude 'usage() {' '_never() { echo x > ~root/leak; }
usage() {'
pm mutate leak-getpwuid "static" claude 'usage() {' '_never() { python3 -c "import pwd; pwd.getpwuid(0)"; }
usage() {'
pm mutate leak-user-var "static" claude 'usage() {' '_never() { echo x > "/x/$USER"; }
usage() {'
pm mutate leak-logname-var "static" claude 'usage() {' '_never() { echo x > "/x/${LOGNAME}"; }
usage() {'
pm mutate leak-tmpdir "outside-claude" claude 'usage() {' 'echo leak > "$TMPDIR/leak.txt"
usage() {'
pm mutate extra-git-config "outside-claude" claude "$HOOKL" "$HOOKL
    git -C \"\$src\" config user.name leak"

# SYMLINKED SKILL DIR (install.sh refuses it before any write; the mutants remove the refusal, then also the
# fresh-dir copy, and the canary must end up changed or the exit 0)
symctl() { local k="$1"
  mksrc_mini "$T/sym-$k-mini"; symcase "$T/sym-$k-mini" "ctl-sym-$k" "$k"; if [[ -z "$FAILED" ]]; then pass; echo "symlinked $k in the source: refused on claude and codex, canary untouched, nothing installed"; else fail "symlink case ($k) red on the real install.sh"; fi; }
for k in dir file agent; do pm symctl "$k"; done
SYMREF='  [[ ! -L "$src/$s" ]] || { echo "install: refusing: source skill $src/$s is a symlink; nothing was written" >&2; exit 1; }'
SYMFILE='  [[ -z "$l" ]] || fail_step "source skill $s contains a symlink outside references/: ${l#"$st"/}"'
SYMAGENT='  [[ ! -L "$a" ]] || { echo "install: refusing: source agent $a is a symlink; nothing was written" >&2; exit 1; }'
SYMCOPY='  mkdir "$st" && [[ ! -L "$st" ]] && cp -R "$src/$s/." "$st" || fail_step "cannot copy skill $s"'
SYMRUN=dir pm mutate sym-no-refusal "sym" claude "$SYMREF" ':'
SYMRUN=dir pm mutate sym-no-refusal-old-copy "sym" claude "$SYMREF" ':' "$SYMCOPY" '  cp -R "$src/$s" "$st" || fail_step "cannot copy skill $s"'
SYMRUN='file' pm mutate sym-file-no-check "sym" claude "$SYMFILE" ':'
SYMRUN=agent pm mutate sym-agent-no-refusal "sym" claude "$SYMAGENT" ':'

pm crashcase mini
pm crashcase full

# CONTROL (last, in the foreground: the FULL tree is the critical path, the pool above runs beside it)
( ctl_mini ) >"$T/ctl-mini.log" 2>&1 & CTLPID=$!
( ctl_full ); CFRC=$?
wait "$CTLPID"; CMRC=$?; cat "$T/ctl-mini.log" >&2
CDIED=0
if [[ $CFRC != 0 || ! -f "$T/ctl-full.failed" ]]; then fail "ctl-full died (rc $CFRC, result file $([[ -f "$T/ctl-full.failed" ]] && echo present || echo missing))"; CDIED=1; fi
if [[ $CMRC != 0 || ! -f "$T/ctl-mini.failed" ]]; then fail "ctl-mini died (rc $CMRC, result file $([[ -f "$T/ctl-mini.failed" ]] && echo present || echo missing))"; CDIED=1; fi
if [[ $CDIED == 0 ]]; then
  FAILED="$(cat "$T/ctl-full.failed") $(cat "$T/ctl-mini.failed")"
  if [[ -z "${FAILED// /}" ]]; then pass; echo "control green: static scan; layout, toml schema/name/body, idempotence, verify, tamper, no outside writes (full tree: both; mini tree: claude, codex)"
  else fail "control (unmutated copy of install.sh) red: $FAILED"; fi
fi
pm_collect
echo "$ok ok"
[[ $bad == 0 ]] || { echo "$bad FAIL" >&2; exit 1; }
