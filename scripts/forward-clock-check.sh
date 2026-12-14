#!/usr/bin/env bash
# forward-clock-check.sh -- the regression guard for the date time-bomb class (2026-12-14: a selftest compared a dated
# fixture against the real clock and turned master red at 00:00 UTC). It runs the suites whose verdict could read the
# clock with the clock moved FORWARD (default +30 and +365 days) and fails when a suite that is green on today's clock is
# not green on the shifted one.
#
# No faketime: a `date` shim and a `python3` shim in front of PATH add FAKE_CLOCK_OFFSET_DAYS to the real clock
# (date, time.time, datetime.date.today, datetime.datetime.now/utcnow/today). A suite that PINS its own clock (an
# env such as PROMOTION_TODAY, a --today flag) never reads the shifted one and stays green; a suite that inherits the
# real clock sees the shift and flips. That is the whole detection.
#
# Usage: forward-clock-check.sh [--days N[,N...]] [--suites FILE] [suite ...]     exit 0 | 1 (a verdict flipped) | 2 (usage)
#   --suites FILE  one suite path per line (# comments); default scripts/forward-clock-suites.txt
#   FORWARD_CLOCK_SUBJECT_CMD overrides how a suite runs (default `bash <suite>`); the selftest uses it.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the +30/+365 horizons are the hypothesis that a fixture date
# written today is at most a year out.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
days="30,365"; list="$here/forward-clock-suites.txt"; suites=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --days) days="${2:-}"; shift 2 ;;
    --suites) list="${2:-}"; shift 2 ;;
    -h|--help) sed -n 2,17p "$0"; exit 0 ;;
    -*) echo "forward-clock-check: unknown option $1" >&2; exit 2 ;;
    *) suites+=("$1"); shift ;;
  esac
done
[[ "$days" =~ ^[0-9]+(,[0-9]+)*$ ]] || { echo "forward-clock-check: bad --days '$days'" >&2; exit 2; }
if [[ ${#suites[@]} -eq 0 ]]; then
  [[ -f "$list" ]] || { echo "forward-clock-check: no suite list $list" >&2; exit 2; }
  while IFS= read -r l; do l="${l%%#*}"; l="${l//[[:space:]]/}"; [[ -n "$l" ]] && suites+=("$l"); done <"$list"
fi
[[ ${#suites[@]} -gt 0 ]] || { echo "forward-clock-check: empty suite list" >&2; exit 2; }

real_python="$(command -v python3)" || { echo "forward-clock-check: python3 missing" >&2; exit 2; }
real_date="$(command -v date)"
shim="$(mktemp -d "${TMPDIR:-/tmp}/fwdclock.XXXXXX")"; trap 'rm -rf "$shim"' EXIT

cat >"$shim/date" <<EOF
#!/bin/bash
# date shim: "now" moves forward by FAKE_CLOCK_OFFSET_DAYS; an explicit time (-d -r -v -s) passes through untouched.
real='$real_date'
off="\${FAKE_CLOCK_OFFSET_DAYS:-0}"
for a in "\$@"; do case "\$a" in -d|--date|--date=*|-r|-v*|-s|--set*|--reference*) exec "\$real" "\$@" ;; esac; done
now="\$("\$real" +%s)"; e=\$((now + off * 86400))
if "\$real" -d @0 +%s >/dev/null 2>&1; then exec "\$real" -d "@\$e" "\$@"; else exec "\$real" -r "\$e" "\$@"; fi
EOF
cat >"$shim/python3" <<EOF
#!/bin/bash
# python3 shim: re-enters the real interpreter through a bootstrap that moves the datetime / time clocks forward.
real='$real_python'
flags=()
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -I|-B|-E|-s|-S|-u|-O|-OO|-q|-b|-bb|-d|-v|-P) flags+=("\$1"); shift ;;
    -W|-X) flags+=("\$1" "\$2"); shift 2 ;;
    -W*|-X*) flags+=("\$1"); shift ;;
    *) break ;;
  esac
done
case "\${1:-}" in
  -c) mode=c; shift ;;
  -m) mode=m; shift ;;
  -|"") mode=stdin; [[ "\${1:-}" == "-" ]] && shift ;;
  -*) exec "\$real" "\${flags[@]}" "\$@" ;;
  *) mode=f ;;
esac
isol=0; for f in "\${flags[@]}"; do [[ "\$f" == -I ]] && isol=1; done
exec "\$real" "\${flags[@]}" -c '
import os, sys, time, datetime, runpy
off = float(os.environ.get("FAKE_CLOCK_OFFSET_DAYS", "0")) * 86400
if off:
    _t = time.time; time.time = lambda: _t() + off
    _D, _DT = datetime.date, datetime.datetime
    _td = datetime.timedelta(seconds=off)
    class date(_D):
        @classmethod
        def today(cls):
            return cls.fromordinal((_DT.now() + _td).toordinal())
    class datetime_(_DT):
        @classmethod
        def now(cls, tz=None):
            return cls.fromtimestamp(_t() + off, tz)
        @classmethod
        def utcnow(cls):
            return cls.fromtimestamp(_t() + off, datetime.timezone.utc).replace(tzinfo=None)
        @classmethod
        def today(cls):
            return cls.fromtimestamp(_t() + off)
    datetime_.__name__ = "datetime"; date.__name__ = "date"
    datetime.date, datetime.datetime = date, datetime_
mode, isol, args = sys.argv[1], sys.argv[2] == "1", sys.argv[3:]
if mode == "c":
    sys.argv = ["-c"] + args[1:]; exec(compile(args[0], "<string>", "exec"), {"__name__": "__main__"})
elif mode == "m":
    sys.argv = [args[0]] + args[1:]; runpy.run_module(args[0], run_name="__main__", alter_sys=True)
elif mode == "stdin":
    sys.argv = ["-"] + args; exec(compile(sys.stdin.read(), "<stdin>", "exec"), {"__name__": "__main__"})
else:
    if not isol: sys.path.insert(0, os.path.dirname(os.path.abspath(args[0])))
    sys.argv = args; runpy.run_path(args[0], run_name="__main__")
' "\$mode" "\$isol" "\$@"
EOF
chmod +x "$shim/date" "$shim/python3"

fail=0
for suite in "${suites[@]}"; do
  [[ $suite == /* ]] || suite="$root/$suite"
  [[ -f "$suite" ]] || { echo "FAIL $suite: not a file"; fail=$((fail + 1)); continue; }
  for d in ${days//,/ }; do
    if [[ -n "${FORWARD_CLOCK_SUBJECT_CMD:-}" ]]; then cmd=("$FORWARD_CLOCK_SUBJECT_CMD" "$suite"); else cmd=(bash "$suite"); fi
    log="$shim/out.log"
    (cd "$root" && PATH="$shim:$PATH" FAKE_CLOCK_OFFSET_DAYS="$d" "${cmd[@]}") >"$log" 2>&1; rc=$?
    if [[ $rc -eq 0 ]]; then echo "ok   $suite +${d}d"
    else fail=$((fail + 1)); echo "FAIL $suite +${d}d: rc $rc on a clock $d days ahead (green on today's): a time bomb"; grep -E 'FAIL|fail' "$log" | head -5 | sed 's/^/       /'; fi
  done
done
echo "forward-clock-check: $(( ${#suites[@]} )) suites x [$days] days, $fail FAIL"
[[ $fail -eq 0 ]]
