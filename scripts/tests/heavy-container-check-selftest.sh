#!/usr/bin/env bash
# heavy-container-check-selftest.sh -- scripts/heavy-container-check.py on scratch fixture trees. A compliant heavy suite is green;
#   per rule one fixture breaks it: missing --cpus, missing --user, root --user, missing --rm, a heavy Make target not routed through
#   the serialising wrapper, run-suite.sh that ignores it. Also: a suite NOT classified heavy by the registry is not judged; the
#   heavy class comes from suite-inputs.tsv (tool:docker) and from prepush-host-needs.tsv; a docker run reached through a script the
#   suite calls is judged; no wrapper in the repo = wrapper rule off.
#   BLUNT TEXT RULE (p599): no shell parser. Every textual `docker|podman [container] run` is a site, judged over its window (the
#   rest of the continuation-joined line up to the first ; & | ) ). Every bypass of the two parser rounds is a fixture that must be
#   CAUGHT (closing-quote tail, fake <<, << in a comment, $(docker run), unterminated quote, heredoc to bash, case-in-$(, escaped #,
#   <<-, if ((1<<N)), a flag after ;, source / . heredocs, a flag of a LATER command). Text false positives go ONLY through the
#   allowlist (key + reason); a row without a reason is refused.
#   MUTATIONS: per rule a copy of the checker with that rule disabled passes the fixture that breaks it (RED because of the rule).
#   RATCHET (p592): a violation in the baseline is green; a NEW one is RED; a baseline entry that no longer occurs is RED (STALE);
#   --update-baseline drops stale entries and REFUSES while there is a new finding (baseline untouched); keys carry no line number.
#   ROUND 4 (p605, fail-closed): allow keys hash the full logical line (uncommenting an allowlisted comment is NEW), any non-separator
#   tokens between docker|podman and run|create, join only on an ODD trailing backslash and never past a comment, comment lines
#   are scanned for script references. One mutation per rule below.
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the rule is LAND.md prose, fixtures are synthetic.
# shellcheck disable=SC2016,SC1003  # fixture text is single-quoted on purpose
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

# blunt text rule: there is no notion of quotes, comments, heredocs or substitutions, so each bypass is plain text and is judged
mk; sut '# docker run img true' s/a-selftest.sh
check "a comment mentioning docker run is a site (text false positives go to the allowlist)" 1 "$(n flags)"
mk; sut 'echo "usage:
  more text" ; docker run img true' s/a-selftest.sh
check "closing-quote tail then docker run: caught" 1 "$(n flags)"
mk; sut 'echo "<<EOF"; docker run img true
echo done' s/a-selftest.sh
check "fake << inside quotes: caught" 1 "$(n flags)"
mk; sut 'true # <<EOF
docker run img true' s/a-selftest.sh
check "<< in a comment: caught" 1 "$(n flags)"
mk; sut 'echo "ran: $(docker run img true)"' s/a-selftest.sh
check "\$(docker run) in a string: caught" 1 "$(n flags)"
mk; sut 'x=$(docker run img true)' s/a-selftest.sh
check "\$(docker run) bare: caught" 1 "$(n flags)"
mk; sut 'echo "never closed
docker run img true' s/a-selftest.sh
check "unterminated quote: caught" 1 "$(n flags)"
mk; sut 'cat <<EOF | bash
docker run img true
EOF' s/a-selftest.sh
check "heredoc to bash: caught" 1 "$(n flags)"
mk; sut 'x=$(case $a in a) echo 1;; esac; docker run img true)' s/a-selftest.sh
check "case ... ) inside \$(: caught" 1 "$(n flags)"
mk; sut 'echo \# ; docker run img true' s/a-selftest.sh
check "escaped # (fake comment): caught" 1 "$(n flags)"
mk; sut 'echo ${x#a}; docker run img true' s/a-selftest.sh
check "\${x#a} (fake comment): caught" 1 "$(n flags)"
mk; sut 'cat <<-EOF
	x
	EOF
docker run img true' s/a-selftest.sh
check "<<- with a tab-stripped delimiter: caught" 1 "$(n flags)"
mk; sut 'if ((1<<2)); then docker run img true; fi' s/a-selftest.sh
check "if ((1<<N)): caught" 1 "$(n flags)"
mk; sut 'while ((1<<2)); do docker run img true; done' s/a-selftest.sh
check "while ((1<<N)): caught" 1 "$(n flags)"
mk; sut 'source /dev/stdin <<EOF
docker run img true
EOF' s/a-selftest.sh
check "source heredoc: caught" 1 "$(n flags)"
mk; sut '. /dev/stdin <<EOF
docker run img true
EOF' s/a-selftest.sh
check ". heredoc: caught" 1 "$(n flags)"
mk; sut 'cmd=bash; $cmd <<EOF
docker run img true
EOF' s/a-selftest.sh
check "variable-command heredoc: caught" 1 "$(n flags)"
mk; sut 'docker run img true; echo --cpus 2 --user 1000 --rm' s/a-selftest.sh
check "flags of a LATER command (after ;) do not count: caught" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 img true; echo --user 1000' s/a-selftest.sh
check "a flag AFTER ; does not count" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 img true && echo --user 1000' s/a-selftest.sh
check "a flag after && does not count" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 img true || echo --user 1000' s/a-selftest.sh
check "a flag after || does not count" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 img true | grep --user 1000' s/a-selftest.sh
check "a flag after | does not count" 1 "$(n flags)"
mk; sut 'x=$(docker run --rm --cpus 2 img true) --user 1000' s/a-selftest.sh
check "a flag after ) does not count" 1 "$(n flags)"
mk; sut 'docker container run --rm --cpus 2 img true' s/a-selftest.sh
check "docker container run is a site" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 --user 0 img true' s/a-selftest.sh
check "--user 0: root" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 --user root:root img true' s/a-selftest.sh
check "--user root:root: root" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 --user 0:1000 img true' s/a-selftest.sh
check "--user 0:1000: root" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 -u 1000 img true' s/a-selftest.sh
check "-u 1000: accepted" 0 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 --user 1000:0 img true' s/a-selftest.sh
check "--user 1000:0: non-root uid accepted" 0 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 \
  --user 1000 img true' s/a-selftest.sh
check "a flag on a continuation line counts" 0 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 img true
echo --user 1000' s/a-selftest.sh
check "a flag on the NEXT physical line does not count" 1 "$(n flags)"
mk; sut 'docker run --rm --cpus 2 --user 1000 img true; docker run img true' s/a-selftest.sh
check "two sites on one line: the second is judged on its own window" 1 "$(n flags)"

# allowlist: the only way a text false positive is waived; a reason is mandatory; a stale row fails
al="$T/r/scripts/heavy-container-allow.tsv"
aseed() { python3 -I -B "${SCRIPT:-$chk}" --root "$T/r" --keys > "$T/akeys.txt" 2>/dev/null; awk -F'\t' '{print $0 "\t" "text false positive"}' "$T/akeys.txt" > "$al"; }
mk; sut '# docker run img true' s/a-selftest.sh; aseed
check "allowlisted text false positive: exit 0" 0 "$(rc)"
check "allowlist row has a reason column" 5 "$(awk -F'\t' '{print NF}' "$al" | head -1)"
sut '# docker run img true
docker run img other' s/a-selftest.sh
check "a NEW site beside an allowlisted one: exit 1" 1 "$(rc)"
sut 'true' s/a-selftest.sh
check "allowlist row that no longer occurs: STALE-ALLOW, exit 1" 1 "$(run | grep -c '^STALE-ALLOW')"
mk; sut '# docker run img true' s/a-selftest.sh; aseed; awk -F'\t' '{print $1 "\t" $2 "\t" $3 "\t" $4}' "$al" > "$al.x"; mv "$al.x" "$al"
check "allowlist row without a reason: refused (exit 2)" 2 "$(rc)"

# ratchet: the baseline lists today's findings by stable key; new = RED, stale = RED, --update-baseline only removes
bl="$T/r/scripts/heavy-container-baseline.tsv"
seed() { python3 -I -B "$chk" --root "$T/r" --keys > "$T/keys.txt" 2>/dev/null; cp "$T/keys.txt" "$bl"; }
upd() { python3 -I -B "${SCRIPT:-$chk}" --root "$T/r" --update-baseline; }
V1='docker run --rm --cpus 2 img true'
V2='docker run --rm --cpus 2 img other'
mk; sut "$V1" s/a-selftest.sh; seed
check "baseline holds the violation: exit 0" 0 "$(rc)"
check "baseline holds the violation: no FAIL line" 0 "$(run | grep -c '^FAIL')"
check "baseline key has no line number" 0 "$(grep -cE ':[0-9]+' "$bl")"
sut "

$V1" s/a-selftest.sh
check "same violation moved to another line: still baselined" 0 "$(rc)"
sut "$V1
$V2" s/a-selftest.sh
check "NEW violation beside a baselined one: exit 1" 1 "$(rc)"; check "NEW violation: one FAIL line" 1 "$(run | grep -c '^FAIL')"
sut 'true' s/a-selftest.sh
check "violation fixed but left in the baseline (stale): exit 1" 1 "$(rc)"; check "stale: one STALE line" 1 "$(run | grep -c '^STALE')"
check "stale: no FAIL line" 0 "$(run | grep -c '^FAIL')"

mk; sut "$V1" s/a-selftest.sh; seed; sut 'true' s/a-selftest.sh
upd >/dev/null 2>&1; check "update-baseline drops the stale entry: exit 0" 0 "$?"
check "update-baseline: baseline now empty" 0 "$(grep -vc '^#' "$bl")"; check "after the update the check is green" 0 "$(rc)"
mk; sut "$V1" s/a-selftest.sh; seed; before="$(shasum "$bl")"
sut "$V1
$V2" s/a-selftest.sh
upd >"$T/u.out" 2>&1; check "update-baseline with a new finding: REFUSED (exit 1)" 1 "$?"
check "refused update leaves the baseline byte-identical" "$before" "$(shasum "$bl")"
check "refusal says REFUSED" 1 "$(grep -c REFUSED "$T/u.out")"
mk; sut "$V1" s/a-selftest.sh
upd >/dev/null 2>&1; check "update-baseline with no baseline file and a finding: refused, no file created" 1 "$([[ -e $bl ]] && echo 0 || echo 1)"
mk; sut "$V1
$V1" s/a-selftest.sh; seed
check "two identical violations get two keys" 2 "$(grep -vc '^#' "$bl")"; check "two identical baselined: green" 0 "$(rc)"
sut "$V1
$V1
$V1" s/a-selftest.sh
check "a third identical violation is NEW: exit 1" 1 "$(rc)"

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
mut wrapper 'if wrapper and os.path.basename(wrapper) not in body:' 'if False:' f_wrap
mut runsuite 'if os.path.isfile(rs) and' 'if False and' f_rsw
mut registry 'any(c in ("tool:docker", "tool:podman") for c in r[1:])' 'False' f_reg
f_new()   { mk; sut "$V1" s/a-selftest.sh; seed; sut "$V1
$V2" s/a-selftest.sh; }
f_stale() { mk; sut "$V1" s/a-selftest.sh; seed; sut 'true' s/a-selftest.sh; }
f_str()   { mk; sut 'echo "u:
  b
  docker run img true"' s/a-selftest.sh; }
f_hd()    { mk; sut 'cat <<'"'"'EOF'"'"'
docker run img true
EOF' s/a-selftest.sh; }
mut baseline 'new = [(k, f) for k, f in keyed if k not in base and k not in allow]' 'new = []' f_new
mut stale 'stale = sorted(base - cur)' 'stale = []' f_stale

# blunt-rule switches: each fixture is caught (RED); the switch flipped in a copy lets it through (green)
f_join()  { mk; sut 'docker run --rm \
  --cpus 2 --user 1000 img true' s/a-selftest.sh; }
f_anypos() { mk; sut 'echo "x"; echo "usage: docker run img true"' s/a-selftest.sh; }
f_window() { mk; sut 'docker run --rm --cpus 2 img true; echo --user 1000' s/a-selftest.sh; }
smut() { # name, from, to, fixture fn, want-unmutated, want-mutated
  local name="$1"
  if ! python3 -I - "$chk" "$T/mut.py" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s:
    sys.exit(3)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  then echo "FAIL mutant $name: pattern not found in checker"; bad=$((bad + 1)); return; fi
  "$4"
  check "mutant $name: unmutated $5" "$6" "$(SCRIPT="$chk" rc)"; check "mutant $name: mutated flips" "$7" "$(SCRIPT="$T/mut.py" rc)"
}
# join: a compliant continued command is green; without the join it is RED
smut join 'R_JOIN = True' 'R_JOIN = False' f_join green 0 1
# anypos: the bypass fixture (docker run text in an echo, no command position) is RED; command-position-only lets it through
smut anypos 'R_ANYPOS = True' 'R_ANYPOS = False' f_anypos RED 1 0
smut window 'R_WINDOW = True' 'R_WINDOW = False' f_window RED 1 0
mut rcpus 'R_CPUS = True' 'R_CPUS = False' f_cpus
mut ruser 'R_USER = True' 'R_USER = False' f_user
mut rnonroot 'R_NONROOT = True' 'R_NONROOT = False' f_root
mut rrm 'R_RM = True' 'R_RM = False' f_rm
f_site2() { mk; sut 'podman run img true' s/a-selftest.sh; }
smut podman 'SITE = re.compile(r"""\b(docker|podman)' 'SITE = re.compile(r"""\b(docker)' f_site2 RED 1 0
f_site3() { mk; sut 'docker container run img true' s/a-selftest.sh; }
smut container '(?:\s+[^\s;&|)]+)*?' '(?:\s+(?!container)[^\s;&|)]+)*?' f_site3 RED 1 0
f_allow() { mk; sut '# docker run img true' s/a-selftest.sh; aseed; }
smut allow 'if k not in base and k not in allow]' 'if k not in base]' f_allow green 0 1
f_noreason() { mk; sut '# docker run img true' s/a-selftest.sh; aseed; awk -F'\t' '{print $1 "\t" $2 "\t" $3 "\t" $4 "\t"}' "$al" > "$al.x"; mv "$al.x" "$al"; }
smut reason 'if len(c) < 5 or not c[4].strip():' 'if False:' f_noreason RED 2 0
f_sa() { mk; sut '# docker run img true' s/a-selftest.sh; aseed; sut 'true' s/a-selftest.sh; }
smut staleallow 'return 1 if (new or stale or stale_allow) else 0' 'return 1 if (new or stale) else 0' f_sa RED 1 0

# p605 round 4 (all fail-closed): context-bound allow keys, broader site match, odd-backslash join, comment script refs
smut2() { # like smut, but the fixture (and its seeded allowlist) is rebuilt under each script
  local name="$1"
  if ! python3 -I - "$chk" "$T/mut.py" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s:
    sys.exit(3)
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  then echo "FAIL mutant $name: pattern not found in checker"; bad=$((bad + 1)); return; fi
  local g m
  SCRIPT="$chk" "$4"; g="$(SCRIPT="$chk" rc)"
  SCRIPT="$T/mut.py" "$4"; m="$(SCRIPT="$T/mut.py" rc)"
  check "mutant $name: unmutated RED" 1 "$g"; check "mutant $name: mutated passes (RED means the rule bites)" 0 "$m"
}
f_ctx() { mk; sut '# docker run img true' s/a-selftest.sh; aseed; sut 'docker run img true' s/a-selftest.sh; }
smut2 ctx 'out.append(Hit(m.group(1), win, txt))' 'out.append(Hit(m.group(1), win, txt[m.start():m.end() + len(win)]))' f_ctx RED 1 0
f_ctx2() { mk; sut 'docker run img true; echo a' s/a-selftest.sh; aseed; sut 'docker run img true; echo b' s/a-selftest.sh; }
smut2 ctxafter 'out.append(Hit(m.group(1), win, txt))' 'out.append(Hit(m.group(1), win, txt[m.start():m.end() + len(win)]))' f_ctx2 RED 1 0
f_ctx3() { mk; sut 'echo a; docker run img true' s/a-selftest.sh; aseed; sut 'echo b; docker run img true' s/a-selftest.sh; }
smut2 ctxbefore 'out.append(Hit(m.group(1), win, txt))' 'out.append(Hit(m.group(1), win, txt[m.start():m.end() + len(win)]))' f_ctx3 RED 1 0
f_gopt() { mk; sut 'docker --context x run img true' s/a-selftest.sh; }
smut globalopt '(?:\s+[^\s;&|)]+)*?' '(?:\s+container)?' f_gopt RED 1 0
f_gopt2() { mk; sut 'docker -H tcp://h:1 run img true' s/a-selftest.sh; }
smut globalopt2 '(?:\s+[^\s;&|)]+)*?' '(?:\s+container)?' f_gopt2 RED 1 0
f_qdock() { mk; sut '"docker" run img true' s/a-selftest.sh; }
smut quotedword 'SITE = re.compile(r"""\b(docker|podman)["'"'"']?' 'SITE = re.compile(r"""\b(docker|podman)' f_qdock RED 1 0
f_qrun() { mk; sut 'docker "run" img true' s/a-selftest.sh; }
smut quotedrun '\s+["'"'"']?(?:run|create)' '\s+(?:run|create)' f_qrun RED 1 0
f_create() { mk; sut 'docker create img true' s/a-selftest.sh; }
smut create '(?:run|create)\b' '(?:run)\b' f_create RED 1 0
f_bsp() { mk; sut 'docker run img true \'" "'
  --rm --cpus 2 --user 1000' s/a-selftest.sh; }
smut backslashspace 'odd_backslashes(txt) and' 'txt.rstrip().endswith("\\") and' f_bsp RED 1 0
f_dbl() { mk; sut 'docker run img true \\
  --rm --cpus 2 --user 1000' s/a-selftest.sh; }
smut doublebackslash 'odd_backslashes(txt) and' 'txt.rstrip().endswith("\\") and' f_dbl RED 1 0
f_cmtcont() { mk; sut '# docker run \
--rm --cpus 2 --user 1000 img true' s/a-selftest.sh; }
smut commentjoin ' and not txt.lstrip().startswith("#"):' ':' f_cmtcont RED 1 0
f_cref() { mk; sut '# bash s/helper.sh' s/a-selftest.sh; sut 'docker run img true' s/helper.sh; }
smut commentref '            if d < depth:' '            if d < depth and not txt.lstrip().startswith("#"):' f_cref RED 1 0
f_cref2() { mk; sut '# x \
bash s/helper.sh' s/a-selftest.sh; sut 'docker run img true' s/helper.sh; }
check "comment ending in a backslash then a script ref: helper judged" 1 "$(f_cref2; n flags)"
f_odd() { mk; sut 'docker run --rm img true \
  --cpus 2 --user 1000' s/a-selftest.sh; }
check "single trailing backslash still joins (flags on the next line count)" 0 "$(f_odd; rc)"

# --update-baseline must refuse a new finding; mutated, it accepts one
f_upd() { mk; sut "$V1" s/a-selftest.sh; seed; sut "$V1
$V2" s/a-selftest.sh; }
if python3 -I - "$chk" "$T/mut.py" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = "if a.update_baseline:\n        if new:"
if a not in s:
    sys.exit(3)
open(sys.argv[2], "w").write(s.replace(a, "if a.update_baseline:\n        if False:", 1))
PY
then
  f_upd
  check "mutant update: unmutated refuses the new finding" 1 "$(SCRIPT="$chk" upd >/dev/null 2>&1; echo $?)"
  check "mutant update: mutated accepts it (RED means the refusal bites)" 0 "$(SCRIPT="$T/mut.py" upd >/dev/null 2>&1; echo $?)"
else echo "FAIL mutant update: pattern not found in checker"; bad=$((bad + 1)); fi

echo "$ok ok, $bad failed"
[[ $bad == 0 ]]
