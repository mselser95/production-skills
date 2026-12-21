#!/usr/bin/env bash
# heavy-container-check-selftest.sh -- scripts/heavy-container-check.py on scratch fixture trees. A compliant heavy suite is green;
#   per rule one fixture breaks it: missing --cpus, missing --user, root --user, missing --rm, a heavy Make target not routed through
#   the serialising wrapper, run-suite.sh that ignores it. Also: a suite NOT classified heavy by the registry is not judged; the
#   heavy class comes from suite-inputs.tsv (tool:docker) and from prepush-host-needs.tsv; a docker run reached through a script the
#   suite calls is judged; a docker run inside a quoted string or a comment is not; no wrapper in the repo = wrapper rule off.
#   MUTATIONS: per rule a copy of the checker with that rule disabled passes the fixture that breaks it (RED because of the rule).
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the rule is LAND.md prose, fixtures are synthetic.
# shellcheck disable=SC2016  # fixture text is single-quoted on purpose
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
chk="$root/scripts/heavy-container-check.py"
T="$(mktemp -d "${TMPDIR:-/tmp}/heavyctr.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ok=0; bad=0
check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; ok=$((ok + 1)); else echo "FAIL $1 (want '$2', got '$3')"; bad=$((bad + 1)); fi; }
GOOD='docker run --rm --init --cpus 2 --user 1000:1000 --pids-limit 2048 --network none img true'

mk() { # fresh compliant fixture root $T/r: heavy suite a-selftest.sh (tool:docker), light suite b-selftest.sh
  rm -rf "$T/r"; mkdir -p "$T/r/s" "$T/r/benchmarks" "$T/r/scripts"
  printf '#!/usr/bin/env bash\n%s\n' "$GOOD" > "$T/r/s/a-selftest.sh"
  printf '#!/usr/bin/env bash\necho hi\n' > "$T/r/s/b-selftest.sh"
  printf '%s\t%s\t%s\n%s\t%s\n' s/a-selftest.sh . tool:docker s/b-selftest.sh . > "$T/r/benchmarks/suite-inputs.tsv"
  : > "$T/r/benchmarks/prepush-host-needs.tsv"
  printf 'suite:\n\t@bash scripts/run-suite.sh $(S)\n' > "$T/r/Makefile"
  printf '#!/usr/bin/env bash\nbash "$1"\n' > "$T/r/scripts/run-suite.sh"
}
sut() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$T/r/$2"; }
run() { python3 -I -B "${SCRIPT:-$chk}" --root "$T/r"; }
rc() { run >/dev/null 2>&1; echo $?; }
n() { run 2>/dev/null | grep -c "^FAIL $1 "; }

mk; check "compliant heavy suite: exit 0" 0 "$(rc)"
check "compliant heavy suite: no FAIL line" 0 "$(run | grep -c '^FAIL')"
check "summary says no wrapper -> rule not enforced" 1 "$(run | grep -c 'wrapper rule not enforced')"

mk; sut 'docker run --rm --user 1000 img true' s/a-selftest.sh
check "missing --cpus: flags FAIL" 1 "$(n flags)"; check "missing --cpus: exit 1" 1 "$(rc)"
mk; sut 'docker run --rm --cpus 2 img true' s/a-selftest.sh
check "missing --user: flags FAIL" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 --user 0:0 img true' s/a-selftest.sh
check "root --user 0:0: flags FAIL" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 -u root img true' s/a-selftest.sh
check "root -u root: flags FAIL" 1 "$(n flags)"
mk; sut 'docker run --cpus 2 --user 1000 img true' s/a-selftest.sh
check "missing --rm: flags FAIL" 1 "$(n flags)"
mk; sut 'docker run -d --cpus 2 --user 1000 img true' s/a-selftest.sh
check "-d without --rm: flags FAIL" 1 "$(n flags)"
mk; sut 'podman run --rm img true' s/a-selftest.sh
check "podman run judged too" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus=2 --user="$(id -u):$(id -g)" img true' s/a-selftest.sh
check "--cpus=2 and a variable --user accepted" 0 "$(n flags)"
mk; sut 'timeout 60 docker run --rm \
  --cpus 2 \
  --user 1000:1000 img true' s/a-selftest.sh
check "backslash continuation joined" 0 "$(n flags)"

mk; sut 'docker run img true' s/b-selftest.sh
check "non-heavy suite is not judged" 0 "$(n flags)"
mk; sut 'bash helper.sh' s/b-selftest.sh; sut 'docker run img true' s/helper.sh
check "docker run in a script a NON-heavy suite calls: not judged" 0 "$(n flags)"
mk; sut 'bash s/helper.sh' s/a-selftest.sh; sut 'docker run img true' s/helper.sh
check "docker run in a script the heavy suite calls: judged" 1 "$(n flags)"
mk; printf 's/b-selftest.sh\tdocker\n' >> "$T/r/benchmarks/prepush-host-needs.tsv"; sut 'docker run img true' s/b-selftest.sh
check "heavy via prepush-host-needs.tsv" 1 "$(n flags)"
mk; sut '# docker run img true
echo "docker run img true"
echo "$(docker run --rm --cpus 2 --user 1 img true)"' s/a-selftest.sh
check "comment and quoted string not judged; \$( inside quotes is" 0 "$(n flags)"

mk; printf 'heavy:\n\tdocker run img true\n' >> "$T/r/Makefile"
check "Make target with a bare docker run: flags FAIL" 1 "$(n flags)"
mk; printf 'x:\n\t@bash s/b-selftest.sh\n' >> "$T/r/Makefile"
check "Make target running only a light suite: not judged" 0 "$(n flags)"

# wrapper rule: the repo has scripts/heavy.sh
mk; printf '#!/usr/bin/env bash\nexec "$@"\n' > "$T/r/scripts/heavy.sh"
check "wrapper present, run-suite.sh ignores it: wrapper FAIL" 1 "$(n wrapper)"
printf '#!/usr/bin/env bash\nbash scripts/heavy.sh bash "$1"\n' > "$T/r/scripts/run-suite.sh"
printf 'suite:\n\t@bash scripts/heavy.sh bash s/a-selftest.sh\nhb:\n\t@bash s/a-selftest.sh\n' > "$T/r/Makefile"
check "wrapper present: routed target ok, unrouted heavy target FAILs" 1 "$(n wrapper)"
printf 'suite:\n\t@bash scripts/heavy.sh bash s/a-selftest.sh\n' > "$T/r/Makefile"
check "wrapper present, everything routed: green" 0 "$(rc)"

# mutations
mut() { # name, python-source substring, replacement, fixture builder fn
  local name="$1" from="$2" to="$3" fix="$4"
  if ! python3 -I - "$chk" "$T/mut.py" "$from" "$to" <<'PY'
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s:
    sys.exit(3)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  then echo "FAIL mutant $name: pattern not found in checker"; bad=$((bad + 1)); return; fi
  "$fix"
  local g m; g="$(SCRIPT="$chk" rc)"; m="$(SCRIPT="$T/mut.py" rc)"
  check "mutant $name: unmutated RED on its fixture" 1 "$g"; check "mutant $name: mutated passes (RED means the rule bites)" 0 "$m"
  mk; check "mutant $name: clean fixture still green" 0 "$(SCRIPT="$T/mut.py" rc)"
}
f_cpus() { mk; sut 'docker run --rm --user 1000 img true' s/a-selftest.sh; }
f_user() { mk; sut 'docker run --rm --cpus 2 img true' s/a-selftest.sh; }
f_root() { mk; sut 'docker run --rm --cpus 2 --user root img true' s/a-selftest.sh; }
f_rm()   { mk; sut 'docker run --cpus 2 --user 1000 img true' s/a-selftest.sh; }
f_wrap() { mk; printf 'x\n' > "$T/r/scripts/heavy.sh"; printf 'suite:\n\t@bash scripts/heavy.sh bash s/a-selftest.sh\nhb:\n\t@bash s/a-selftest.sh\n' > "$T/r/Makefile"; printf 'bash scripts/heavy.sh\n' > "$T/r/scripts/run-suite.sh"; }
f_rsw()  { mk; printf 'x\n' > "$T/r/scripts/heavy.sh"; printf 'suite:\n\t@bash scripts/heavy.sh bash s/a-selftest.sh\n' > "$T/r/Makefile"; }
f_reg()  { mk; sut 'docker run img true' s/a-selftest.sh; }
mut cpus   'if not re.search(r'"'"'(^|\s)--cpus(=|\s)'"'"', args):' 'if False:' f_cpus
mut user   'if not m:
        miss.append("--user")
    elif' 'if not m:
        pass
    elif' f_user
mut root   'elif re.fullmatch(' 'elif False and re.fullmatch(' f_root
mut rm     'if not re.search(r'"'"'(^|\s)--rm(\s|$)'"'"', args):' 'if False:' f_rm
mut wrapper 'if wrapper and os.path.basename(wrapper) not in body:' 'if False:' f_wrap
mut runsuite 'if os.path.isfile(rs) and' 'if False and' f_rsw
mut registry 'any(c in ("tool:docker", "tool:podman") for c in r[1:])' 'False' f_reg

echo "$ok ok, $bad failed"
[[ $bad == 0 ]]
