#!/usr/bin/env bash
# mutant.sh -- shared helper for mutation cases (rule R46, docs/RULES.md).
# A mutation counts as "caught" only if the mutant PARSES and the EXACT degraded outcome is asserted. Comparing "outcome differs
# from the real one" is not proof: a mutant with a syntax error differs too, and the case then passes for the wrong reason.
#
# Use in a selftest, after the mutant file is written and BEFORE it is run:
#   source "$here/scripts/tests/lib/mutant.sh"
#   mutant_parses "$tmp/mutant.sh" || { fail "mutant $name does not parse"; continue; }   # a broken mutant is a FAIL, not a catch
#   out="$(bash "$tmp/mutant.sh" 2>&1)"; rc=$?
#   [[ $rc == 3 && $out == "refused: x" ]] && echo "MUTATION-RED: $name"                # the exact degraded outcome
# Bad:  [[ "$(bash "$tmp/mutant.sh")" != "$real" ]] && echo "MUTATION-RED: $name"        # a syntax error also differs
# mutant_parses <file>: picks the parser by extension, else by shebang: bash -n (.sh, bash/sh), py_compile (.py, python),
# gofmt -e (.go), yaml.safe_load (.yml/.yaml). Returns 0 parses, 1 does not parse (message on stderr), 2 cannot check.
mutant_parses() {
  local f="${1:-}" kind="" first="" msg
  [[ -n "$f" && -f "$f" ]] || { echo "mutant_parses: no such file: ${f:-<none>}" >&2; return 2; }
  case "$f" in
    *.sh | *.bash) kind='sh' ;; *.py) kind=py ;; *.go) kind=go ;; *.yml | *.yaml) kind=yaml ;;
    *) IFS= read -r first <"$f" || true
       case "$first" in '#!'*python*) kind=py ;; '#!'*bash* | '#!'*/sh*) kind='sh' ;; esac ;;
  esac
  case "$kind" in
    sh) msg="$(bash -n "$f" 2>&1)" ;;
    py) msg="$(python3 -I -B -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$f" 2>&1)" ;;
    go) command -v gofmt >/dev/null || { echo "mutant_parses: gofmt missing" >&2; return 2; }; msg="$(gofmt -e "$f" 2>&1 >/dev/null)" ;;
    yaml) msg="$(python3 -I -B -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1]))' "$f" 2>&1)" ;;
    *) echo "mutant_parses: cannot tell the language of $f" >&2; return 2 ;;
  esac || { echo "mutant_parses: $f does not parse: ${msg%%$'\n'*}" >&2; return 1; }
  return 0
}
