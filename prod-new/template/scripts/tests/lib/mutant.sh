#!/usr/bin/env bash
# mutant.sh -- shared helper for mutation cases (rule R51, docs/RULES.md).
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

# ---- p748: mut_make / mut_expect (bash 3.2 and Linux safe, no bash4 constructs) --------------------------------------------
# mutant_parses (above) is the parse guard they use.
#
#   mut_make <src> <dst> <anchor> <replacement>   write <dst> = <src> with the anchor replaced; FAILS (rc 1, reason on stderr) unless
#       - the anchor occurs EXACTLY once in <src> (the count is reported),
#       - the result is non-empty and differs byte for byte from <src> (Trivial Compiler Equivalence, lite),
#       - its sha256 was not already produced in this suite run (a duplicate mutant is a second copy of one proof),
#       - it PARSES: bash -n (.sh), python3 -m py_compile (.py), node --check (.mjs/.js); a stillborn mutant is excluded, not counted.
#     On a refusal <dst> is removed, so a refused mutant can never be run by mistake.
#   mut_expect <name> <want_rc> <want_text> -- <cmd...>   run cmd; print `MUTATION-RED: <name>` ONLY if rc == want_rc AND the
#     combined output contains want_text; otherwise FAIL (rc 1) showing the wanted and the got rc and text.
#
# State: MUT_STATE (a mktemp -d "${TMPDIR:-/tmp}/mutlib.XXXXXX" dir; call mut_init ONCE in the main shell before any $(...) use, lazy otherwise; holds the hashes of this run; mut_cleanup removes it). Call mut_cleanup from
# the suite's EXIT trap.
#
# Why (new mutation cases should use this helper, not a hand-rolled mkmut/mcase): Papadakis et al., "Trivial Compiler Equivalence: A
# Large Scale Empirical Study of a Simple, Fast and Effective Equivalent Mutant Detection Technique", ICSE 2015 (identical and duplicate
# mutants are refused); the mutation-testing literature excludes "stillborn" mutants (those that do not compile or parse) instead of
# counting them as killed, e.g. Jia and Harman, "An Analysis and Survey of the Development of Mutation Testing", IEEE TSE 2011.
# Incidents it closes (2026-12-21): a crashing mutant counted as caught, an anchor that matched nothing, an equivalent mutant.

mut_init() {
  if [ -z "${MUT_STATE:-}" ] || [ ! -d "$MUT_STATE" ]; then
    MUT_STATE="$(mktemp -d "${TMPDIR:-/tmp}/mutlib.XXXXXX")" || return 1
    export MUT_STATE
  fi
  : >> "$MUT_STATE/hashes"
}
mut_cleanup() { [ -n "${MUT_STATE:-}" ] && [ -d "$MUT_STATE" ] && rm -rf "$MUT_STATE"; MUT_STATE=; return 0; }

_mut_sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

_mut_refuse() { # DST REASON
  rm -f "$1"
  echo "  FAIL [mutant $(basename "$1")]: $2" >&2
  return 1
}

mut_make() {
  local src="$1" dst="$2" anchor="$3" repl="$4" n h
  [ "$#" -eq 4 ] || { echo "  FAIL [mut_make]: usage: mut_make SRC DST ANCHOR REPLACEMENT" >&2; return 1; }
  [ -s "$src" ] || { echo "  FAIL [mut_make]: source $src missing or empty" >&2; return 1; }
  mut_init || return 1
  n="$(MUT_SRC="$src" MUT_A="$anchor" python3 -I -c 'import os,sys
sys.stdout.write(str(open(os.environ["MUT_SRC"],"rb").read().count(os.environ["MUT_A"].encode())))')" || { _mut_refuse "$dst" "cannot count the anchor"; return 1; }
  [ -n "$anchor" ] || { _mut_refuse "$dst" "empty anchor"; return 1; }
  [ "$n" = 1 ] || { _mut_refuse "$dst" "anchor occurs $n times in $src, must be exactly once"; return 1; }
  MUT_SRC="$src" MUT_DST="$dst" MUT_A="$anchor" MUT_R="$repl" python3 -I -c 'import os
s=open(os.environ["MUT_SRC"],"rb").read()
open(os.environ["MUT_DST"],"wb").write(s.replace(os.environ["MUT_A"].encode(),os.environ["MUT_R"].encode()))' || { _mut_refuse "$dst" "cannot write the mutant"; return 1; }
  [ -s "$dst" ] || { _mut_refuse "$dst" "the mutant is empty"; return 1; }
  cmp -s "$src" "$dst" && { _mut_refuse "$dst" "the mutant is byte-identical to $src (equivalent)"; return 1; }
  h="$(_mut_sha "$dst")"
  # grep -c exits 1 on a count of 0: read the count, never the rc
  n="$(grep -cx "$h" "$MUT_STATE/hashes")"
  if [ "$n" != 0 ]; then _mut_refuse "$dst" "duplicate mutant (sha256 $h already produced in this run)"; return 1; fi
  case "$dst" in
    *.sh) mutant_parses "$dst" >/dev/null 2>&1 || { _mut_refuse "$dst" "stillborn: bash -n rejects it"; return 1; } ;;
    *.py) mutant_parses "$dst" >/dev/null 2>&1 || { _mut_refuse "$dst" "stillborn: python3 -m py_compile rejects it"; return 1; } ;;
    *.mjs|*.js) node --check "$dst" >/dev/null 2>&1 || { _mut_refuse "$dst" "stillborn: node --check rejects it"; return 1; } ;;
  esac
  echo "$h" >> "$MUT_STATE/hashes"
  return 0
}

mut_expect() {
  local name="$1" want_rc="$2" want_text="$3" out rc
  [ "$#" -ge 5 ] && [ "$4" = -- ] || { echo "  FAIL [mut_expect $name]: usage: mut_expect NAME RC TEXT -- CMD..." >&2; return 1; }
  shift 4
  out="$("$@" 2>&1)"; rc=$?
  if [ "$rc" = "$want_rc" ] && [ -n "$want_text" ] && case "$out" in *"$want_text"*) true ;; *) false ;; esac; then
    echo "MUTATION-RED: $name"
    return 0
  fi
  echo "  FAIL [mutation $name not RED]: want rc=$want_rc text='$want_text'; got rc=$rc output='$(printf '%s' "$out" | head -c 300)'" >&2
  return 1
}
