#!/usr/bin/env bash
# zizmor-check.sh -- run the independent workflow analyser zizmor (https://docs.zizmor.sh/) over this repo's workflows and the
# template's, OFFLINE (no GitHub token, no network at analysis time), and FAIL only on a finding that benchmarks/zizmor-baseline.tsv
# does not accept. The home-grown fitness checks (workflow-permissions, actions-pinned, checkout-persist, image-pinned) judge what we
# thought of; zizmor is a second opinion from a maintained rule set (notes/cycles/2026-12-16-zizmor-audit.md has the triage).
#   zizmor-check.sh [--baseline FILE] [--update] [PATH...]
# PATH default: .github/workflows prod-new/template/.github/workflows (workflow files, relative to the repo root).
# Pin: ci/zizmor-requirements.txt (version + sha256 of the wheels). The binary is `$ZIZMOR` if set, else `zizmor` on PATH IF it is the
# pinned version, else a venv under $ZIZMOR_VENV (default ${TMPDIR:-/tmp}/zizmor-venv-<version>) built with pip --require-hashes.
# Persona `regular` (minimal false positives); inline `zizmor: ignore` comments are NOT honoured (--no-ignores): the baseline is the one
# place a finding is accepted. Fingerprint = ident, file, annotation, first line of the flagged text (no line numbers: they drift);
# a fingerprint may occur at most as often as its baseline count. A baseline row with no finding is a NOTE (the fix landed: drop the row).
# Exit 0 clean | 1 new finding, or nothing analysed | 2 usage / tool unavailable.
# provenance: candidate (ttl 2027-06-30) -- pinning: false
set -uo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
baseline="$root/benchmarks/zizmor-baseline.tsv"; update=0; paths=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --baseline) baseline="${2:?--baseline FILE}"; shift 2 ;;
    --update) update=1; shift ;;
    -h|--help) sed -n 2,14p "$0"; exit 0 ;;
    -*) echo "zizmor-check: unknown flag $1" >&2; exit 2 ;;
    *) paths+=("$1"); shift ;;
  esac
done
[[ ${#paths[@]} -gt 0 ]] || paths=(.github/workflows prod-new/template/.github/workflows)
req="$root/ci/zizmor-requirements.txt"
want=$(sed -n 's/^zizmor==\([0-9][0-9.]*\).*/\1/p' "$req" | head -n1)
[[ -n "$want" ]] || { echo "zizmor-check: no zizmor== pin in $req" >&2; exit 2; }

bin="${ZIZMOR:-}"
if [[ -z "$bin" ]] && command -v zizmor >/dev/null 2>&1; then bin=$(command -v zizmor); fi
if [[ -n "$bin" ]] && [[ "$("$bin" --version 2>/dev/null)" != "zizmor $want" ]]; then
  [[ -n "${ZIZMOR:-}" ]] && { echo "zizmor-check: \$ZIZMOR is not zizmor $want" >&2; exit 2; }
  bin=""
fi
if [[ -z "$bin" ]]; then
  venv="${ZIZMOR_VENV:-${TMPDIR:-/tmp}/zizmor-venv-$want}"
  if [[ "$("$venv/bin/zizmor" --version 2>/dev/null)" != "zizmor $want" ]]; then
    rm -rf "$venv"
    python3 -m venv "$venv" && "$venv/bin/pip" -q --disable-pip-version-check install --require-hashes --only-binary=:all: -r "$req" \
      || { echo "zizmor-check: cannot install zizmor $want from $req" >&2; exit 2; }
  fi
  bin="$venv/bin/zizmor"
fi

out=$(mktemp "${TMPDIR:-/tmp}/zizmor-out.XXXXXX"); trap 'rm -f "$out"' EXIT
cd "$root" || exit 2
"$bin" --offline --no-progress --color never --no-ignores --persona regular --format json --no-exit-codes "${paths[@]}" >"$out" 2>"$out.err"
rc=$?
if [[ $rc -eq 3 ]]; then echo "zizmor-check: FAIL: zizmor collected no workflow under ${paths[*]} (a check of nothing)" >&2; rm -f "$out.err"; exit 1; fi
[[ $rc -eq 0 ]] || { echo "zizmor-check: zizmor exited $rc" >&2; tail -n 5 "$out.err" >&2; rm -f "$out.err"; exit 2; }
n=$(grep -c "audit: zizmor: .* completed" "$out.err" || true); rm -f "$out.err"
[[ "$n" -gt 0 ]] || { echo "zizmor-check: FAIL: zizmor analysed no workflow under ${paths[*]} (a check of nothing)" >&2; exit 1; }

python3 -I - "$out" "$baseline" "$update" "$n" "$want" <<'PY'
import collections, json, re, sys
out, base, update, n, want = sys.argv[1:6]
fps = collections.Counter()
for f in json.load(open(out)):
    p = [l for l in f["locations"] if l["symbolic"]["kind"] == "Primary"][0]
    file = p["symbolic"]["key"]["Local"]["verbatim_path"]
    feat = re.sub(r"\s+", " ", p["concrete"]["feature"].strip().split("\n")[0])[:100]
    fps["\t".join([f["ident"], file, p["symbolic"]["annotation"], feat])] += 1
if update == "1":
    with open(base, "w") as w:
        w.write("# Accepted zizmor findings (persona regular, offline), CHECKED by scripts/zizmor-check.sh: it fails on a finding not listed here\n"
                "# (or listed fewer times). Columns (TAB): count, ident, file, annotation, flagged text. Regenerate: scripts/zizmor-check.sh --update.\n"
                "# Every row is triaged in notes/cycles/2026-12-16-zizmor-audit.md; a NEW row needs a triage line there.\n")
        for k in sorted(fps):
            w.write("%d\t%s\n" % (fps[k], k))
    print("zizmor-check: baseline rewritten, %d fingerprints" % len(fps)); sys.exit(0)
acc = collections.Counter()
try:
    for ln in open(base):
        if ln.strip() and not ln.startswith("#"):
            c, rest = ln.rstrip("\n").split("\t", 1)
            acc[rest] += int(c)
except OSError:
    print("zizmor-check: cannot read baseline %s" % base, file=sys.stderr); sys.exit(2)
new = [(k, c - acc.get(k, 0)) for k, c in sorted(fps.items()) if c > acc.get(k, 0)]
for k in sorted(set(acc) - set(fps)):
    print("zizmor-check: NOTE: baseline row has no finding any more (drop it): " + k.replace("\t", " | "))
for k, extra in new:
    print("zizmor-check: FAIL: new finding x%d: %s" % (extra, k.replace("\t", " | ")), file=sys.stderr)
if new:
    sys.exit(1)
print("zizmor-check: zizmor %s over %s workflow files, %d findings, all in the baseline" % (want, n, sum(fps.values())))
PY
