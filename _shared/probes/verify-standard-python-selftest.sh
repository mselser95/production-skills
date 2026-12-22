#!/usr/bin/env bash
# verify-standard-python-selftest.sh -- the verifier of verify-standard.sh's PYTHON adapter (lang_run_python).
#
# WHY. The adapter maps each language-bound row to the tools the Python service template pins
# (prod-new/modules/service-python: uv lock --check, uv run pytest / ruff check / ruff format --check / mypy, gates/audit.py).
# A row with no sound Python equivalent prints NA with a reason. This suite proves, on a fixture project: (1) a compliant project passes
# every row the adapter owns and the verdict is PARTIAL, never COMPLETE; (2) a planted violation per checkable row turns THAT row FAIL
# and the exit 1; (3) per row, a mutation of the probe that neuters the row's check lets the violation through, so the case in (2)
# bites; (4) the Go path is untouched (a language with no adapter is still refused, --group is refused on a python repo).
# The advisory audit needs the network, so the fixture's gates/audit.py is a stub (exit 0, or exit 1 in the violation): that pins the
# adapter's WIRING (a failing audit or a missing gates/audit.py reddens the row), not the audit's own verdicts.
#
# provenance: candidate
# ttl: 2027-03-31
# pinning: false
#
# python3 and uv are hard requirements in CI: with CI=true (or PYTHON_SELFTEST_REQUIRE_UV=1) a host without them FAILS.
# Anywhere else it prints "SKIP: ..." and exits 0, which is never a pass of the adapter and never counted as one.
# The fixture's dev tools (ruff, mypy, pytest) are installed by `uv sync` into a venv under the scratch dir (needs a package index).
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false   # race-classes GITMAINT: no detached `git maintenance` after a fixture commit while the case copies or removes the repo
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
probe="$here/verify-standard.sh"
need=0; [[ "${CI:-}" == true || -n "${PYTHON_SELFTEST_REQUIRE_UV:-}" ]] && need=1
miss=""
command -v python3 >/dev/null 2>&1 || miss=" python3"
command -v uv >/dev/null 2>&1 || miss="$miss uv"
if [[ -n "$miss" ]]; then
  if (( need )); then echo "FAIL: required python tooling missing:$miss (CI must have python3 and uv)"; exit 1; fi
  echo "SKIP: python tooling not installed (missing:$miss); the python adapter was NOT exercised -- this is not a pass"
  exit 0
fi

BASE="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
W="$(mktemp -d "$BASE/vs-python-selftest.XXXXXX")"
trap 'rm -rf "${W:?}"' EXIT
export UV_PROJECT_ENVIRONMENT="$W/venv" UV_NO_PROGRESS=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$W/bin"

pass=0; failed=0
ok() { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); echo "FAIL $1"; }

# the compliant fixture: a one-package uv project, committed, with a lock, a stub audit, lint-, format-, type- and test-clean code
FIX="$W/fixture"; mkdir -p "$FIX/src/fx" "$FIX/tests" "$FIX/gates"
printf '[project]\nname = "fx"\nversion = "0.1.0"\nrequires-python = ">=3.11"\ndependencies = []\n\n[dependency-groups]\ndev = ["mypy==2.4.1", "pytest==9.2.0", "ruff==0.17.6"]\n\n[tool.pytest.ini_options]\npythonpath = ["src"]\ntestpaths = ["tests"]\n\n[tool.ruff]\nline-length = 100\n\n[tool.mypy]\nstrict = true\nmypy_path = "src"\nfiles = ["src", "tests"]\n' >"$FIX/pyproject.toml"
printf 'def add(a: int, b: int) -> int:\n    return a + b\n' >"$FIX/src/fx/__init__.py"
printf 'from fx import add\n\n\ndef test_adds() -> None:\n    assert add(1, 2) == 3\n' >"$FIX/tests/test_add.py"
printf 'raise SystemExit(0)\n' >"$FIX/gates/audit.py"
printf '.venv/\n__pycache__/\n.mypy_cache/\n.ruff_cache/\n.pytest_cache/\n' >"$FIX/.gitignore"
( cd "$FIX" && git init -q && uv lock -q >/dev/null 2>&1 && uv sync -q --locked >/dev/null 2>&1 \
  && git add -A && git commit -qm fixture ) || { echo "FAIL: could not build the fixture (uv lock/sync needs a package index)"; exit 1; }

U="$W/u"
fresh() { rm -rf "${U:?}"; cp -R "$FIX" "$U"; }
# run <probe> <path-prefix> [args] -> OUT, RC
run() { local pr="$1" pp="$2"; shift 2; OUT=$(cd "$W" && PATH="$pp:$PATH" bash "$pr" "$@" "$U" 2>&1); RC=$?; }
rowverdict() { printf '%s\n' "$OUT" | awk -v d="$1" '$1 == d { print $2; exit }'; }
commit_u() { ( cd "$U" && git add -A && git commit -qm change ); }

# --- (1) compliant fixture -------------------------------------------------------------------------------------------------
fresh; run "$probe" "$W/bin"
[[ $RC -eq 0 ]] && ok || bad "compliant fixture: exit $RC, want 0: $(tail -n 5 <<<"$OUT" | tr '\n' ' ')"
for r in dependency-lockfile build tests lint format typecheck vuln-scan; do
  [[ "$(rowverdict $r)" == PASS ]] && ok || bad "compliant fixture: row $r is '$(rowverdict $r)', want PASS"
done
grep -q 'VERDICT: PARTIAL (python adapter)' <<<"$OUT" && ok || bad "compliant fixture: verdict is not PARTIAL"
grep -q 'VERDICT: COMPLETE' <<<"$OUT" && bad "compliant fixture: a non-Go run printed COMPLETE" || ok
for r in race coverage coverage-ratchet fuzz property-tests benchmarks language-agnostic-rows; do
  [[ "$(rowverdict $r)" == NA ]] && ok || bad "compliant fixture: row $r is '$(rowverdict $r)', want an explicit NA"
done
[[ -n "$(printf '%s\n' "$OUT" | awk '$1 == "coverage" { $1 = $2 = ""; print }' | tr -d ' ')" ]] && ok || bad "an NA row carries no reason"

# --- (2) planted violations, one per row; (3) the probe mutated so the row's check is inert ------------------------------------
# violate <row> <label> <function body applying the violation to $U> ; mutate <old> <new> (a probe copy with the check neutered)
mutant() { # mutant <old> <new> -> $W/mut.sh, fails the case when the edit did not apply
  python3 -I - "$probe" "$W/mut.sh" "$1" "$2" <<'PY'
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s:
    sys.exit(3)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
}
case_row() { # case_row <row> <stub-path> <old> <new>   ($U already holds the violation)
  local row="$1" pp="$2" old="$3" new="$4"
  run "$probe" "$pp"
  if [[ "$(rowverdict "$row")" == FAIL && $RC -eq 1 ]]; then ok; else bad "violation for $row: row is '$(rowverdict "$row")' exit $RC, want FAIL / 1"; fi
  if mutant "$old" "$new"; then
    run "$W/mut.sh" "$pp"
    [[ "$(rowverdict "$row")" != FAIL ]] && ok || bad "mutation of $row: the violation still reddens the row (the neutered check is not the one that bites)"
  else bad "mutation of $row did not apply (the probe text changed: update this case)"; fi
}

fresh; printf 'def add(a: int, b: int) -> int:\n    return a +\n' >"$U/src/fx/__init__.py"; commit_u
case_row build "$W/bin" "lang_try b uv run --locked python -m compileall" 'b_rc=0; b_ev=mutated; :'

fresh; sed -i.bak 's/== 3/== 4/' "$U/tests/test_add.py"; rm -f "$U/tests/test_add.py.bak"; commit_u
case_row tests "$W/bin" 'lang_try t uv run --locked pytest -q' 't_rc=0; t_ev=mutated'

fresh; printf 'import os\n\n\ndef add(a: int, b: int) -> int:\n    return a + b\n' >"$U/src/fx/__init__.py"; commit_u
case_row lint "$W/bin" 'lang_try l uv run --locked ruff check' 'l_rc=0; l_ev=mutated'

fresh; printf 'def add(a: int,b: int) -> int:\n    return a+b\n' >"$U/src/fx/__init__.py"; commit_u
case_row format "$W/bin" 'lang_try f uv run --locked ruff format --check' 'f_rc=0; f_ev=mutated'

fresh; printf '\n\ndef bad() -> int:\n    return "x"\n' >>"$U/src/fx/__init__.py"; commit_u
case_row typecheck "$W/bin" 'lang_try y uv run --locked mypy' 'y_rc=0; y_ev=mutated'

fresh; ( cd "$U" && git rm -q --cached uv.lock && git commit -qm untrack ) >/dev/null 2>&1
case_row dependency-lockfile "$W/bin" 'if [[ -f uv.lock ]] && git ls-files --error-unmatch uv.lock >/dev/null 2>&1; then' 'if true; then'

fresh; sed -i.bak 's/>=3.11/>=3.12/' "$U/pyproject.toml"; rm -f "$U/pyproject.toml.bak"; commit_u # the lock no longer matches pyproject.toml
case_row dependency-lockfile "$W/bin" 'lang_try k uv lock --check' 'k_rc=0; k_ev=mutated'

fresh; printf 'raise SystemExit(1)\n' >"$U/gates/audit.py"; commit_u # the audit reports a finding
case_row vuln-scan "$W/bin" 'lang_try v uv run --locked python gates/audit.py' 'v_rc=0; v_ev=mutated'

fresh; rm -f "$U/gates/audit.py"; commit_u
case_row vuln-scan "$W/bin" 'lang_table_row vuln-scan FAIL "no gates/audit.py: the dependency audit is not wired (the template'"'"'s audit target)"' 'lang_table_row vuln-scan PASS "mutated"'

# --- (4) the Go path and the dispatch point -------------------------------------------------------------------------------------
fresh; run "$probe" "$W/bin" --group suite
[[ $RC -eq 2 ]] && grep -q 'Go-only' <<<"$OUT" && ok || bad "--group on a python repo: exit $RC, want 2 with the Go-only message"
fresh # an unrecognised language is still refused, with the unchanged message
OUT=$(cd "$W" && PROD_LANG=cpp bash "$probe" "$U" 2>&1); RC=$?
[[ $RC -eq 2 ]] && grep -q "this probe implements the GO toolchain only; detected 'cpp'" <<<"$OUT" && ok || bad "PROD_LANG=cpp: exit $RC, want the unchanged refusal (2)"
fresh; rm -f "$U/pyproject.toml"
OUT=$(cd "$W" && PROD_LANG=python bash "$probe" "$U" 2>&1); RC=$?
[[ $RC -eq 2 ]] && grep -q 'no pyproject.toml' <<<"$OUT" && ok || bad "PROD_LANG=python without pyproject.toml: exit $RC, want 2"

echo "verify-standard-python-selftest: $pass ok, $failed failed"
[[ $failed -eq 0 ]]
