#!/usr/bin/env bash
# zizmor-check.sh -- run the independent workflow analyser zizmor (https://docs.zizmor.sh/) over this repo's workflows and the
# template's, OFFLINE (no GitHub token, no network at analysis time), and FAIL only on a finding that benchmarks/zizmor-baseline.tsv
# does not accept. The home-grown fitness checks (workflow-permissions, actions-pinned, checkout-persist, image-pinned) judge what we
# thought of; zizmor is a second opinion from a maintained rule set (notes/cycles/2026-12-16-zizmor-audit.md has the triage).
#   zizmor-check.sh [--baseline FILE] [--update] [--online] [PATH...]
# --online (p337): drop --offline so zizmor's network audits run too (impostor-commit, ref-confusion, known-vulnerable-actions,
# stale-action-refs, archived-uses, ref-version-mismatch). They need a token: GH_TOKEN from the environment, read-only is
# enough; it is exported to zizmor as GH_TOKEN and never printed. No token -> exit 2 (an online check that silently went offline is a check of
# less). A finding the offline baseline lacks is accepted only by benchmarks/zizmor-online-baseline.tsv (the online-only rows; --online --update
# rewrites that file with exactly the findings the main baseline does not accept). Offline runs ignore that file.
# PATH default: .github/workflows prod-new/template/.github/workflows (workflow files, relative to the repo root).
# Pin: ci/zizmor-requirements.txt (version + sha256 of the wheels). The binary is `$ZIZMOR` if set, else `zizmor` on PATH IF it is the
# pinned version, else a venv under $ZIZMOR_VENV (default ${XDG_CACHE_HOME:-$HOME/.cache}/production-skills/zizmor-venv-<version>, 0700, refused if a symlink / foreign-owned / group- or world-writable) built with pip --require-hashes.
# Persona `regular` (minimal false positives); inline `zizmor: ignore` comments are NOT honoured (--no-ignores): the baseline is the one
# place a finding is accepted. Fingerprint = ident, file, annotation, first line of the flagged text (no line numbers: they drift);
# a fingerprint may occur at most as often as its baseline count. A baseline row with no finding is a NOTE (the fix landed: drop the row).
# A relative $XDG_CACHE_HOME / $ZIZMOR_VENV / $HOME-less run is REFUSED (exit 2): the script cd's to the repo root, so a relative path would
# be checked against one dir and executed from another. The base dir (XDG_CACHE_HOME or ~/.cache) is refused when it is a symlink.
# The venv dir is deleted/rebuilt ONLY if empty, or if it holds pyvenv.cfg AND .production-skills-zizmor-venv (written by this script); anything else exit 2.
# The venv path is CANONICALIZED (cd -P / shell-only '..' normalisation) before any comparison: it is refused when it is /, the repo root,
# HOME or any ANCESTOR of HOME (so $HOME/, $HOME//, $HOME/./ and a parent of HOME fail), and, with no $ZIZMOR_VENV, unless strictly below the cache
# base. pyvenv.cfg and the marker must be regular files, not symlinks.
# RESIDUAL (out of scope by threat model): same-uid tampering of the venv's contents -- a process running as you can already replace this script.
# In particular a FORGED marker (pyvenv.cfg + marker planted by the same uid) in an ARBITRARY non-HOME directory passed as $ZIZMOR_VENV is
# still deleted: the marker proves "written by a script run as you", nothing more. Documented residual, not closed.
# Exit 0 clean | 1 new finding, or nothing analysed | 2 usage / tool unavailable.
# provenance: candidate (ttl 2027-06-30) -- pinning: false
set -uo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
baseline="$root/benchmarks/zizmor-baseline.tsv"; update=0; online=0; paths=()
online_baseline="$root/benchmarks/zizmor-online-baseline.tsv"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --baseline) baseline="${2:?--baseline FILE}"; shift 2 ;;
    --update) update=1; shift ;;
    --online) online=1; shift ;;
    --online-baseline) online_baseline="${2:?--online-baseline FILE}"; shift 2 ;;
    -h|--help) sed -n 2,28p "$0"; exit 0 ;;
    -*) echo "zizmor-check: unknown flag $1" >&2; exit 2 ;;
    *) paths+=("$1"); shift ;;
  esac
done
[[ ${#paths[@]} -gt 0 ]] || paths=(.github/workflows prod-new/template/.github/workflows)
req="$root/ci/zizmor-requirements.txt"
want=$(sed -n 's/^zizmor==\([0-9][0-9.]*\).*/\1/p' "$req" | head -n1)
[[ -n "$want" ]] || { echo "zizmor-check: no zizmor== pin in $req" >&2; exit 2; }

# lexnorm PATH: shell-only normalisation of an absolute path ('//', '/./', trailing '/', '..' segments); no filesystem access.
lexnorm() {
  local acc="" seg rest="${1#/}"
  local IFS=/
  for seg in $rest; do
    case "$seg" in ""|.) ;; ..) acc="${acc%/*}" ;; *) acc="$acc/$seg" ;; esac
  done
  printf '%s\n' "${acc:-/}"
}
# canon PATH: the real path. An existing dir: cd -P && pwd -P. Otherwise the deepest existing ancestor is resolved that way and
# the (lexically normalised) rest appended. Shell-only on purpose: python3 may be a stub, and a stub must not decide a deletion.
canon() {
  local d t="" c
  if [[ -d "$1" ]]; then (cd -P "$1" && pwd -P); return; fi
  d=$(lexnorm "$1")
  while [[ ! -d "$d" && "$d" != / ]]; do t="/${d##*/}$t"; d="${d%/*}"; [[ -n "$d" ]] || d=/; done
  c=$(cd -P "$d" && pwd -P) || return 1
  printf '%s\n' "${c%/}$t"
}

bin="${ZIZMOR:-}"
if [[ -z "$bin" ]] && command -v zizmor >/dev/null 2>&1; then bin=$(command -v zizmor); fi
if [[ -n "$bin" ]] && [[ "$("$bin" --version 2>/dev/null)" != "zizmor $want" ]]; then
  [[ -n "${ZIZMOR:-}" ]] && { echo "zizmor-check: \$ZIZMOR is not zizmor $want" >&2; exit 2; }
  bin=""
fi
if [[ -z "$bin" ]]; then
  # The venv is EXECUTED, so it lives in a per-user dir nobody else can write (a predictable /tmp name was a planted-dir/symlink
  # code-execution hole). Default ${XDG_CACHE_HOME:-$HOME/.cache}/production-skills/zizmor-venv-<version>; $ZIZMOR_VENV overrides, and
  # the same checks apply: the venv dir and its parent must not be symlinks, must be ours, and not group/world writable.
  if [[ -n "${ZIZMOR_VENV:-}" ]]; then
    venv="$ZIZMOR_VENV"; base=""
    [[ "$venv" == /* ]] || { echo "zizmor-check: ZIZMOR_VENV must be an absolute path (got '$venv')" >&2; exit 2; }
  else
    base="${XDG_CACHE_HOME:-}"
    if [[ -z "$base" ]]; then
      [[ -n "${HOME:-}" ]] || { echo "zizmor-check: HOME unset (and no XDG_CACHE_HOME / ZIZMOR_VENV)" >&2; exit 2; }
      base="$HOME/.cache"
    fi
    [[ "$base" == /* ]] || { echo "zizmor-check: the cache base '$base' must be an absolute path (a relative XDG_CACHE_HOME is invalid)" >&2; exit 2; }
    # the base dir itself is not ours to create or fix, but it must not be a symlink we would then follow into the venv
    if [[ -L "$base" ]]; then echo "zizmor-check: refusing $base: it is a symlink" >&2; exit 2; fi
    venv="$base/production-skills/zizmor-venv-$want"
  fi
  # CANONICALIZE before any comparison or deletion ($HOME/, $HOME//, $HOME/./, ancestors of HOME and '..' all denote a dir the raw
  # string compare misses). The raw leaf and its raw parent are checked for symlinks first: canonicalizing would follow them away.
  while [[ "$venv" == */ && "$venv" != / ]]; do venv="${venv%/}"; done
  rawparent=$(dirname "$venv")
  for d in "$rawparent" "$venv"; do
    if [[ -L "$d" ]]; then echo "zizmor-check: refusing $d: it is a symlink" >&2; exit 2; fi
  done
  vraw="$venv"
  venv=$(canon "$venv") || { echo "zizmor-check: cannot resolve $vraw" >&2; exit 2; }
  chome=""; [[ -n "${HOME:-}" ]] && chome=$(canon "$HOME")
  croot=$(canon "$root")
  if [[ "$venv" == "/" || "$venv" == "$croot" || ( -n "$chome" && ( "$venv" == "$chome" || "$chome" == "$venv"/* ) ) ]]; then
    echo "zizmor-check: refusing to delete $vraw: not a venv this script created (it is HOME, an ancestor of HOME, /, or the repo root)" >&2; exit 2
  fi
  if [[ -n "$base" ]]; then
    cbase=$(canon "$base") || { echo "zizmor-check: cannot resolve $base" >&2; exit 2; }
    [[ "$venv" == "${cbase%/}"/?* ]] || { echo "zizmor-check: refusing $vraw: not strictly below the cache base $base" >&2; exit 2; }
  fi
  vparent=$(dirname "$venv")
  if [[ ! -e "$vparent" && ! -L "$vparent" ]]; then (umask 077 && mkdir -p "$vparent") || { echo "zizmor-check: cannot create $vparent" >&2; exit 2; }; fi
  for d in "$vparent" "$venv"; do
    [[ -e "$d" || -L "$d" ]] || continue
    if [[ -L "$d" ]]; then echo "zizmor-check: refusing $d: it is a symlink" >&2; exit 2; fi
    [[ -d "$d" ]] || { echo "zizmor-check: refusing $d: not a directory" >&2; exit 2; }
    st=$(stat -c '%u %a' "$d" 2>/dev/null || stat -f '%u %Lp' "$d" 2>/dev/null) || { echo "zizmor-check: cannot stat $d" >&2; exit 2; }
    if [[ "${st%% *}" != "$(id -u)" ]]; then echo "zizmor-check: refusing $d: not owned by uid $(id -u)" >&2; exit 2; fi
    if (( (8#${st##* }) & 8#022 )); then echo "zizmor-check: refusing $d: group- or world-writable (mode ${st##* })" >&2; exit 2; fi
  done
  if [[ "$("$venv/bin/zizmor" --version 2>/dev/null)" != "zizmor $want" ]]; then
    # DELETION GUARD: $venv may be user data (ZIZMOR_VENV=$HOME/Documents once got wiped). Delete it ONLY when it is (a) empty, or
    # (b) a venv THIS script made: pyvenv.cfg at its top level AND the marker file this script writes on creation. Else exit 2.
    if [[ -e "$venv" ]]; then
      marker="$venv/.production-skills-zizmor-venv"
      if [[ "$venv" == "/" || "$venv" == "${chome:-/nonexistent}" ]]; then
        echo "zizmor-check: refusing to delete $vraw: not a venv this script created" >&2; exit 2
      elif [[ -z "$(find "$venv" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
        rmdir "$venv" || { echo "zizmor-check: cannot remove empty $venv" >&2; exit 2; }
      elif [[ -f "$venv/pyvenv.cfg" && ! -L "$venv/pyvenv.cfg" && -f "$marker" && ! -L "$marker" ]]; then
        rm -rf "$venv"
      else
        echo "zizmor-check: refusing to delete $vraw: not a venv this script created" >&2
        if [[ -f "$venv/pyvenv.cfg" ]]; then echo "zizmor-check: it looks like a venv without our marker; if it is yours to lose, remove it by hand: rm -rf -- '$venv'" >&2
        else echo "zizmor-check: point ZIZMOR_VENV at a new or empty directory, or move your files out of it" >&2; fi
        exit 2
      fi
    fi
    # built under umask 077 (a permissive caller umask must not leave a 0777 venv that is executed in this same run), then chmod 700
    ( umask 077 && python3 -m venv "$venv" && chmod 700 "$venv" && "$venv/bin/pip" -q --disable-pip-version-check install --require-hashes --only-binary=:all: -r "$req" && printf '%s\n' "$want" >"$venv/.production-skills-zizmor-venv" ) \
      || { echo "zizmor-check: cannot install zizmor $want from $req" >&2; exit 2; }
  fi
  bin="$venv/bin/zizmor"
fi

zflags=(--offline)
if [[ $online -eq 1 ]]; then
  tok="${GH_TOKEN:-}"
  [[ -n "$tok" ]] || { echo "zizmor-check: --online needs GH_TOKEN in the environment (read-only is enough)" >&2; exit 2; }
  export GH_TOKEN="$tok"; unset tok; zflags=()
fi
out=$(mktemp "${TMPDIR:-/tmp}/zizmor-out.XXXXXX"); trap 'rm -f "$out"' EXIT
cd "$root" || exit 2
"$bin" "${zflags[@]}" --no-progress --color never --no-ignores --persona regular --format json --no-exit-codes "${paths[@]}" >"$out" 2>"$out.err"
rc=$?
if [[ $rc -eq 3 ]]; then echo "zizmor-check: FAIL: zizmor collected no workflow under ${paths[*]} (a check of nothing)" >&2; rm -f "$out.err"; exit 1; fi
[[ $rc -eq 0 ]] || { echo "zizmor-check: zizmor exited $rc" >&2; tail -n 5 "$out.err" >&2; rm -f "$out.err"; exit 2; }
n=$(grep -c "audit: zizmor: .* completed" "$out.err" || true); rm -f "$out.err"
[[ "$n" -gt 0 ]] || { echo "zizmor-check: FAIL: zizmor analysed no workflow under ${paths[*]} (a check of nothing)" >&2; exit 1; }

python3 -I - "$out" "$baseline" "$update" "$n" "$want" "$online" "$online_baseline" <<'PY'
import collections, json, re, sys
out, base, update, n, want, online, obase = sys.argv[1:8]
fps = collections.Counter()
for f in json.load(open(out)):
    p = [l for l in f["locations"] if l["symbolic"]["kind"] == "Primary"][0]
    file = p["symbolic"]["key"]["Local"]["verbatim_path"]
    feat = re.sub(r"\s+", " ", p["concrete"]["feature"].strip().split("\n")[0])[:100]
    fps["\t".join([f["ident"], file, p["symbolic"]["annotation"], feat])] += 1
def load(path):
    acc = collections.Counter()
    for ln in open(path):
        if ln.strip() and not ln.startswith("#"):
            c, rest = ln.rstrip("\n").split("\t", 1)
            acc[rest] += int(c)
    return acc
if update == "1" and online == "1":
    try:
        main = load(base)
    except OSError:
        print("zizmor-check: cannot read baseline %s" % base, file=sys.stderr); sys.exit(2)
    extra = {k: c - main.get(k, 0) for k, c in fps.items() if c > main.get(k, 0)}
    with open(obase, "w") as w:
        w.write("# Findings only zizmor's ONLINE audits (or a newer tree) add on top of benchmarks/zizmor-baseline.tsv, CHECKED by\n"
                "# scripts/zizmor-check.sh --online. Columns (TAB): count, ident, file, annotation, flagged text.\n"
                "# Regenerate: scripts/zizmor-check.sh --online --update (needs GH_TOKEN). Every row is triaged in notes/cycles/2026-12-16-zizmor-audit.md.\n")
        for k in sorted(extra):
            w.write("%d\t%s\n" % (extra[k], k))
    print("zizmor-check: online baseline rewritten, %d fingerprints" % len(extra)); sys.exit(0)
if update == "1":
    with open(base, "w") as w:
        w.write("# Accepted zizmor findings (persona regular, offline), CHECKED by scripts/zizmor-check.sh: it fails on a finding not listed here\n"
                "# (or listed fewer times). Columns (TAB): count, ident, file, annotation, flagged text. Regenerate: scripts/zizmor-check.sh --update.\n"
                "# Every row is triaged in notes/cycles/2026-12-16-zizmor-audit.md; a NEW row needs a triage line there.\n")
        for k in sorted(fps):
            w.write("%d\t%s\n" % (fps[k], k))
    print("zizmor-check: baseline rewritten, %d fingerprints" % len(fps)); sys.exit(0)
try:
    acc = load(base)
except OSError:
    print("zizmor-check: cannot read baseline %s" % base, file=sys.stderr); sys.exit(2)
if online == "1":
    try:
        acc.update(load(obase))
    except OSError:
        pass
new = [(k, c - acc.get(k, 0)) for k, c in sorted(fps.items()) if c > acc.get(k, 0)]
for k in sorted(set(acc) - set(fps)):
    print("zizmor-check: NOTE: baseline row has no finding any more (drop it): " + k.replace("\t", " | "))
for k, extra in new:
    print("zizmor-check: FAIL: new finding x%d: %s" % (extra, k.replace("\t", " | ")), file=sys.stderr)
if new:
    sys.exit(1)
print("zizmor-check: zizmor %s (%s) over %s workflow files, %d findings, all in the baseline" % (want, "online" if online == "1" else "offline", n, sum(fps.values())))
PY
