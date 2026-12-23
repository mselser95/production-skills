#!/usr/bin/env bash
# suite-inputs-check-selftest.sh -- proves scripts/suite-inputs-check.sh fails on an undeclared read.
#
# Hermetic: one throwaway git repo under a private temp dir (never /tmp itself, never $HOME). It holds
# fake suites; each case swaps only the tsv row. The control row (everything declared) must pass, and
# every mutant row (one declared input dropped) must go RED with the FULL expected report line.
# Needs a real strace: without it this selftest exits 2 (a check that cannot run never passes).
# Ends with "N ok" (the mutation baseline counts it); exit 0 all ok, 1 any failure, 2 cannot run.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail

case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
subject=$here/../suite-inputs-check.sh
[ -r "$subject" ] || { echo "no subject at $subject" >&2; exit 2; }
have_strace=1; command -v strace >/dev/null 2>&1 || have_strace=0
if ((!have_strace)) && { [ -n "${CI:-}" ] || [ -n "${GITHUB_ACTIONS:-}" ]; }; then echo "suite-inputs-check-selftest: strace is not installed; cannot run" >&2; exit 2; fi
command -v git >/dev/null 2>&1 || { echo "git is not installed" >&2; exit 2; }

t=$(mktemp -d "${TMPDIR:-/tmp}/sic-selftest.XXXXXX") || exit 2
trap 'rm -rf -- "$t"' EXIT
r=$(cd "$t" && pwd -P)/repo
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1: $2"; }
# eq <name> <expected> <actual>: full equality, never contains
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected [$2] got [$3]"; fi; }

mkdir -p "$r/suites" "$r/data" "$r/lib" "$r/tools" "$r/benchmarks"
git -C "$r" init -q . && git -C "$r" config user.email t@t && git -C "$r" config user.name t
echo hello >"$r/data/a.txt"
echo 'LIBVAR=1' >"$r/lib/l.sh"
# a native binary: bash never opens it, only execve sees it
cp /bin/true "$r/tools/t.sh"; chmod +x "$r/tools/t.sh"
printf '#!/bin/sh\nexit 0\n' >"$r/tools/s.sh"; chmod +x "$r/tools/s.sh"
echo old >"$r/data/w.txt"; ln -s nowhere "$r/lib/dangling"
printf '#!/usr/bin/env bash\necho x >data/w.txt\nexit 0\n' >"$r/suites/w.sh"
printf '#!/usr/bin/env bash\n{ : <lib/dangling; } 2>/dev/null\nexit 0\n' >"$r/suites/f.sh"
cat >"$r/suites/ok.sh" <<'EOS'
#!/usr/bin/env bash
cat data/a.txt >/dev/null
. lib/l.sh
./tools/t.sh
exit 0
EOS
printf '#!/usr/bin/env bash\ncat data/a.txt >/dev/null\nexit 3\n' >"$r/suites/bad.sh"
printf '#!/usr/bin/env bash\nexit 0\n' >"$r/suites/idle.sh"
printf 'ignored.txt\n' >"$r/.gitignore"
git -C "$r" add -A && git -C "$r" commit -q -m init

tsv=$r/benchmarks/suite-inputs.tsv
run() { (cd "$r" && bash "$subject" --root "$r" "$@" 2>&1); }
T=$'\t'
# every tsv carries the shared tool row (bash runs the suite, cat is the fixture's reader)
row() { printf '@tools%stool:bash%stool:cat\n%s\n' "$T" "$T" "$1" >"$tsv"; }

if ((!have_strace)); then
  # no strace on this host (macOS): the strace-driven cases are CI's (Linux); the @untraceable cases never trace, a stub is enough
  echo "skip: no strace on this host; CI (Linux) runs these cases"
  mkdir -p "$t/stubbin"; printf '#!/bin/sh\nexit 0\n' >"$t/stubbin/strace"; chmod +x "$t/stubbin/strace"; PATH=$t/stubbin:$PATH
fi
if ((have_strace)); then
# 1 control: everything declared
row "suites/ok.sh${T}suites/ok.sh${T}data${T}lib${T}tools"
out=$(run suites/ok.sh); rc=$?
eq control_rc 0 "$rc"
eq control_line $'suite-inputs: suites/ok.sh: VERDICT=ok exit=0 reads=4\nok suites/ok.sh: 4 repo files read, all declared, 2 tools declared' "$out"

# 2 mutants: drop one declared input at a time, each RED with the exact report
row "suites/ok.sh${T}suites/ok.sh${T}lib${T}tools"
out=$(run suites/ok.sh); rc=$?
eq mutant_drop_data_rc 2 "$rc"
eq mutant_drop_data_out $'suite-inputs: suites/ok.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=1 undeclared_tools=0\nUNDECLARED suites/ok.sh reads data/a.txt\nFAIL suites/ok.sh: 1 undeclared of 4 repo files read, 0 undeclared tools' "$out"
[ "$rc" = 2 ] && case $out in *UNDECLARED*) echo "MUTATION-RED: drop-data" ;; esac
row "suites/ok.sh${T}suites/ok.sh${T}data${T}tools"
out=$(run suites/ok.sh); rc=$?
eq mutant_drop_lib_rc 2 "$rc"
eq mutant_drop_lib_out $'suite-inputs: suites/ok.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=1 undeclared_tools=0\nUNDECLARED suites/ok.sh reads lib/l.sh\nFAIL suites/ok.sh: 1 undeclared of 4 repo files read, 0 undeclared tools' "$out"
[ "$rc" = 2 ] && case $out in *UNDECLARED*) echo "MUTATION-RED: drop-lib" ;; esac
row "suites/ok.sh${T}suites/ok.sh${T}data${T}lib"
out=$(run suites/ok.sh); rc=$?
eq mutant_drop_exec_rc 2 "$rc"
eq mutant_drop_exec_out $'suite-inputs: suites/ok.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=1 undeclared_tools=0\nUNDECLARED suites/ok.sh reads tools/t.sh\nFAIL suites/ok.sh: 1 undeclared of 4 repo files read, 0 undeclared tools' "$out"
[ "$rc" = 2 ] && case $out in *UNDECLARED*) echo "MUTATION-RED: drop-exec" ;; esac
row "suites/ok.sh${T}data${T}lib${T}tools"
out=$(run suites/ok.sh); rc=$?
eq mutant_drop_suite_rc 2 "$rc"
eq mutant_drop_suite_out $'suite-inputs: suites/ok.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=1 undeclared_tools=0\nUNDECLARED suites/ok.sh reads suites/ok.sh\nFAIL suites/ok.sh: 1 undeclared of 4 repo files read, 0 undeclared tools' "$out"
[ "$rc" = 2 ] && case $out in *UNDECLARED*) echo "MUTATION-RED: drop-suite" ;; esac

# 3 an untracked, not-ignored file counts as a repo file; an ignored one does not (asserted limit)
echo new >"$r/data/new.txt"; echo ig >"$r/ignored.txt"
printf '#!/usr/bin/env bash\ncat data/new.txt ignored.txt >/dev/null\nexit 0\n' >"$r/suites/u.sh"
row "suites/u.sh${T}suites/u.sh"
out=$(run suites/u.sh); rc=$?
eq untracked_rc 2 "$rc"
eq untracked_out $'suite-inputs: suites/u.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=1 undeclared_tools=0\nUNDECLARED suites/u.sh reads data/new.txt\nFAIL suites/u.sh: 1 undeclared of 2 repo files read, 0 undeclared tools' "$out"
row "suites/u.sh${T}suites/u.sh${T}data"
out=$(run suites/u.sh); rc=$?
eq dir_pathspec_covers_new_file $'0|suite-inputs: suites/u.sh: VERDICT=ok exit=0 reads=2\nok suites/u.sh: 2 repo files read, all declared, 2 tools declared' "$rc|$out"

# a write-only open is not a read: no declaration needed (control: the suite itself is declared)
row "suites/w.sh${T}suites/w.sh"
out=$(run suites/w.sh); rc=$?
eq write_only_is_not_a_read $'0|suite-inputs: suites/w.sh: VERDICT=ok exit=0 reads=1\nok suites/w.sh: 1 repo files read, all declared, 1 tools declared' "$rc|$out"

# an executed program from outside the repo is an input: undeclared fails, declared passes
printf '#!/usr/bin/env bash\nuname >/dev/null\nexit 0\n' >"$r/suites/tool.sh"
row "suites/tool.sh${T}suites/tool.sh"
out=$(run suites/tool.sh); rc=$?
eq undeclared_tool_rc 2 "$rc"
eq undeclared_tool_out $'suite-inputs: suites/tool.sh: VERDICT=UNDECLARED-TOOL exit=2 undeclared_reads=0 undeclared_tools=1\nUNDECLARED-TOOL suites/tool.sh runs uname\nFAIL suites/tool.sh: 0 undeclared of 1 repo files read, 1 undeclared tools' "$out"
row "suites/tool.sh${T}suites/tool.sh${T}tool:uname"
out=$(run suites/tool.sh); eq declared_tool_passes $'0|suite-inputs: suites/tool.sh: VERDICT=ok exit=0 reads=1\nok suites/tool.sh: 1 repo files read, all declared, 2 tools declared' "$?|$out"

# a FAILED open is an input too (the path may appear later); a name or a covering directory declares it
row "suites/f.sh${T}suites/f.sh"
out=$(run suites/f.sh); rc=$?
eq failed_open_rc 2 "$rc"
eq failed_open_out $'suite-inputs: suites/f.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=1 undeclared_tools=0\nUNDECLARED suites/f.sh probes lib/dangling\nFAIL suites/f.sh: 1 undeclared of 1 repo files read, 0 undeclared tools' "$out"
row "suites/f.sh${T}suites/f.sh${T}lib"
out=$(run suites/f.sh); eq failed_open_declared $'0|suite-inputs: suites/f.sh: VERDICT=ok exit=0 reads=1\nok suites/f.sh: 1 repo files read, all declared, 1 tools declared' "$?|$out"

# a relative open after cd is resolved against the real cwd, not the root
printf '#!/usr/bin/env bash\ncd lib && cat l.sh >/dev/null\nexit 0\n' >"$r/suites/cd.sh"
row "suites/cd.sh${T}suites/cd.sh"
out=$(run suites/cd.sh); rc=$?
eq cd_relative_rc 2 "$rc"
eq cd_relative_out $'suite-inputs: suites/cd.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=2 undeclared_tools=0\nUNDECLARED suites/cd.sh reads lib/l.sh\nUNDECLARED suites/cd.sh looks at directory lib\nFAIL suites/cd.sh: 2 undeclared of 2 repo files read, 0 undeclared tools' "$out"
row "suites/cd.sh${T}suites/cd.sh${T}lib"
out=$(run suites/cd.sh); eq cd_relative_declared $'0|suite-inputs: suites/cd.sh: VERDICT=ok exit=0 reads=2\nok suites/cd.sh: 2 repo files read, all declared, 2 tools declared' "$?|$out"

# a stat-only probe is an input, present or absent
printf '#!/usr/bin/env bash\n[ -f data/a.txt ]\n[ -f data/optional.txt ]\nexit 0\n' >"$r/suites/stat.sh"
row "suites/stat.sh${T}suites/stat.sh"
out=$(run suites/stat.sh); rc=$?
eq stat_only_rc 2 "$rc"
eq stat_only_out $'suite-inputs: suites/stat.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=2 undeclared_tools=0\nUNDECLARED suites/stat.sh reads data/a.txt\nUNDECLARED suites/stat.sh probes data/optional.txt\nFAIL suites/stat.sh: 2 undeclared of 2 repo files read, 0 undeclared tools' "$out"
row "suites/stat.sh${T}suites/stat.sh${T}data/a.txt${T}data/optional.txt"
out=$(run suites/stat.sh); eq stat_only_declared $'0|suite-inputs: suites/stat.sh: VERDICT=ok exit=0 reads=2\nok suites/stat.sh: 2 repo files read, all declared, 1 tools declared' "$?|$out"

# an optional file that is absent: its creation would change the result
printf '#!/usr/bin/env bash\ncat data/optional.txt 2>/dev/null\nexit 0\n' >"$r/suites/opt.sh"
row "suites/opt.sh${T}suites/opt.sh"
out=$(run suites/opt.sh); rc=$?
eq absent_optional_rc 2 "$rc"
eq absent_optional_out $'suite-inputs: suites/opt.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=1 undeclared_tools=0\nUNDECLARED suites/opt.sh probes data/optional.txt\nFAIL suites/opt.sh: 1 undeclared of 1 repo files read, 0 undeclared tools' "$out"

# an option-shaped name that is no repo file (a tool stat-ing its own `-c` argument) is no input; a repo file of that name still is
printf '#!/usr/bin/env bash\n[ -e ./-c ]\n[ -e data/-c ]\nexit 0\n' >"$r/suites/dash.sh"
row "suites/dash.sh${T}suites/dash.sh"
out=$(run suites/dash.sh); eq dash_nonexistent_ignored $'0|suite-inputs: suites/dash.sh: VERDICT=ok exit=0 reads=1\nok suites/dash.sh: 1 repo files read, all declared, 1 tools declared' "$?|$out"
echo dashed >"$r/data/-x"
printf '#!/usr/bin/env bash\ncat data/-x >/dev/null\nexit 0\n' >"$r/suites/dashread.sh"
row "suites/dashread.sh${T}suites/dashread.sh"
out=$(run suites/dashread.sh); eq dash_repo_file_read_counts $'2|suite-inputs: suites/dashread.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=1 undeclared_tools=0\nUNDECLARED suites/dashread.sh reads data/-x\nFAIL suites/dashread.sh: 1 undeclared of 2 repo files read, 0 undeclared tools' "$?|$out"
# a repo file of that name that is probed and found absent (the suite removed it first) is still an input: the exists check, not a blanket ignore
printf '#!/usr/bin/env bash\nrm -f data/-x\n[ -e data/-x ]\nexit 0\n' >"$r/suites/dashgone.sh"
row "suites/dashgone.sh${T}suites/dashgone.sh"; printf '@tools%stool:bash%stool:cat%stool:rm\n%s\n' "$T" "$T" "$T" "suites/dashgone.sh${T}suites/dashgone.sh" >"$tsv"
out=$(run suites/dashgone.sh); eq dash_repo_file_probed_counts $'2|suite-inputs: suites/dashgone.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=2 undeclared_tools=0\nUNDECLARED suites/dashgone.sh reads data/-x\nUNDECLARED suites/dashgone.sh probes data/-x\nFAIL suites/dashgone.sh: 2 undeclared of 2 repo files read, 0 undeclared tools' "$?|$out"
rm -f "$r/data/-x"

# a directory listing (glob) declares the DIRECTORY: a list of today's files does not cover it
printf '#!/usr/bin/env bash\nfor f in data/*; do :; done\nexit 0\n' >"$r/suites/glob.sh"
row "suites/glob.sh${T}suites/glob.sh${T}data/a.txt${T}data/new.txt${T}data/w.txt"
out=$(run suites/glob.sh | grep ' lists '); eq glob_listed_dir_needs_dir_pathspec "UNDECLARED suites/glob.sh lists data" "$out"
row "suites/glob.sh${T}suites/glob.sh${T}data"
out=$(run suites/glob.sh); eq glob_dir_declared "0|ok" "$?|$(printf '%s\n' "$out" | sed -n 's/^suite-inputs: [^ ]*: VERDICT=\([^ ]*\) .*/\1/p')"

# git state needs @git; without it the suite is RED, with it green
printf '#!/usr/bin/env bash\ngit rev-parse HEAD >/dev/null\nexit 0\n' >"$r/suites/git.sh"
row "suites/git.sh${T}suites/git.sh${T}tool:git"
out=$(run suites/git.sh | grep '^UNDECLARED-GIT'); eq git_state_undeclared "UNDECLARED-GIT suites/git.sh reads .git (declare @git)" "$out"
row "suites/git.sh${T}suites/git.sh${T}tool:git${T}@git"
out=$(run suites/git.sh | grep -c '^UNDECLARED-GIT'); eq git_state_declared 0 "$out"

# programs run from /tmp (the suite's own fixtures) are not tools
printf '#!/usr/bin/env bash\nd=$(mktemp -d)\ncp /bin/true "$d/zz"\n"$d/zz"\nrm -rf "$d"\nexit 0\n' >"$r/suites/tmpx.sh"
row "suites/tmpx.sh${T}suites/tmpx.sh${T}tool:mktemp${T}tool:cp${T}tool:rm"
out=$(run suites/tmpx.sh); eq tmp_executable_is_not_a_tool $'0|suite-inputs: suites/tmpx.sh: VERDICT=ok exit=0 reads=1\nok suites/tmpx.sh: 1 repo files read, all declared, 4 tools declared' "$?|$out"

# KNOWN LIMITS, pinned: today's behaviour is that these tools are NOT reported. A future fix flips these
# two cases visibly. Both are safe only when the cache key includes the image digest.
printf '#!/usr/bin/env bash\nd=$(mktemp -d)\nprintf "#!/bin/sh\\nexit 0\\n" >"$d/s"\nchmod +x "$d/s"\n"$d/s"\nrm -rf "$d"\nexit 0\n' >"$r/suites/lima.sh"
row "suites/lima.sh${T}suites/lima.sh${T}tool:mktemp${T}tool:chmod${T}tool:rm"
out=$(run suites/lima.sh); eq "KNOWN-LIMIT (a) deleted /tmp script: its #! interpreter sh is not reported" $'0|suite-inputs: suites/lima.sh: VERDICT=ok exit=0 reads=1\nok suites/lima.sh: 1 repo files read, all declared, 4 tools declared' "$?|$out"
printf '#!/usr/bin/env bash\nd=$(mktemp -d)\ncp "$(command -v uname)" "$d/uname"\n"$d/uname" >/dev/null\nrm -rf "$d"\nexit 0\n' >"$r/suites/limb.sh"
row "suites/limb.sh${T}suites/limb.sh${T}tool:mktemp${T}tool:cp${T}tool:rm"
out=$(run suites/limb.sh); eq "KNOWN-LIMIT (b) tool copied into /tmp: uname is not reported" $'0|suite-inputs: suites/limb.sh: VERDICT=ok exit=0 reads=1\nok suites/limb.sh: 1 repo files read, all declared, 4 tools declared' "$?|$out"

# pathspec magic is refused
row "suites/idle.sh${T}:(top)suites"
out=$(run suites/idle.sh); eq pathspec_magic "64|suite-inputs-check: $tsv:2: pathspec magic is not supported: :(top)suites" "$?|$out"

# a directory looked up (`[ -d lib ]`) is an input: covered by a pathspec for it or by a declared file inside it
printf '#!/usr/bin/env bash\n[ -d lib ]\nexit 0\n' >"$r/suites/dirp.sh"
row "suites/dirp.sh${T}suites/dirp.sh"
out=$(run suites/dirp.sh); rc=$?
eq dir_lookup_rc 2 "$rc"
eq dir_lookup_out $'suite-inputs: suites/dirp.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=1 undeclared_tools=0\nUNDECLARED suites/dirp.sh looks at directory lib\nFAIL suites/dirp.sh: 1 undeclared of 1 repo files read, 0 undeclared tools' "$out"
row "suites/dirp.sh${T}suites/dirp.sh${T}lib/l.sh"
out=$(run suites/dirp.sh); eq dir_lookup_declared $'0|suite-inputs: suites/dirp.sh: VERDICT=ok exit=0 reads=1\nok suites/dirp.sh: 1 repo files read, all declared, 1 tools declared' "$?|$out"

# the interpreter of an executed #! script is a tool even though execve never names it
printf '#!/usr/bin/env bash\n./tools/s.sh\nexit 0\n' >"$r/suites/shebang.sh"
row "suites/shebang.sh${T}suites/shebang.sh${T}tools/s.sh"
out=$(run suites/shebang.sh | grep '^UNDECLARED-TOOL'); eq shebang_interpreter_is_a_tool "UNDECLARED-TOOL suites/shebang.sh runs sh" "$out"
row "suites/shebang.sh${T}suites/shebang.sh${T}tools/s.sh${T}tool:sh"
out=$(run suites/shebang.sh | grep -c '^UNDECLARED-TOOL'); eq shebang_interpreter_declared 0 "$out"

# a real tool reached through a symlink in a /tmp shim dir is still that tool
printf '#!/usr/bin/env bash\nd=$(mktemp -d)\nln -s "$(command -v uname)" "$d/uname"\n"$d/uname" >/dev/null\nrm -rf "$d"\nexit 0\n' >"$r/suites/shim.sh"
row "suites/shim.sh${T}suites/shim.sh${T}tool:mktemp${T}tool:ln${T}tool:rm"
out=$(run suites/shim.sh | grep '^UNDECLARED-TOOL'); eq tmp_symlink_to_real_tool "UNDECLARED-TOOL suites/shim.sh runs uname" "$out"
row "suites/shim.sh${T}suites/shim.sh${T}tool:mktemp${T}tool:ln${T}tool:rm${T}tool:uname"
out=$(run suites/shim.sh | grep -c '^UNDECLARED-TOOL'); eq tmp_symlink_declared 0 "$out"

# the dynamic loader exec'd directly is no tool a suite chose (it runs because a declared tool does): never UNDECLARED-TOOL
cat >"$r/suites/loader.sh" <<'EOS'
#!/usr/bin/env bash
for l in /lib64/ld-linux-*.so.* /lib/*-linux-gnu/ld-linux-*.so.* /lib/ld-linux-*.so.* /lib/ld-musl-*.so.*; do
  [ -x "$l" ] && { "$l" /bin/true; exit 0; }
done
exit 0
EOS
row "suites/loader.sh${T}suites/loader.sh"
out=$(run suites/loader.sh | grep -c '^UNDECLARED-TOOL'); eq loader_is_not_a_tool 0 "$out"

# a relative path in a process whose cwd is unknown fails closed (the awk stage on a hand-made trace)
sed -n "/^read -r -d '' AWK <<'AWKEOF'/,/^AWKEOF/p" "$subject" | sed '1d;$d' >"$t/trace.awk"
mkdir -p "$t/tr"
printf 'execve("/usr/bin/bash", ["bash", "suites/x.sh"], 0x0 /* 1 var */) = 0\nclone(child_stack=NULL, flags=CLONE_CHILD_SETTID|SIGCHLD) = 200\n' >"$t/tr/trace.100"
printf 'execve("./tools/x", ["./tools/x"], 0x0 /* 1 var */) = 0\n' >"$t/tr/trace.200"
printf 'execve("./tools/y", ["./tools/y"], 0x0 /* 1 var */) = 0\n' >"$t/tr/trace.300"
out=$(awk -v ROOT=/rt -v SUITE=suites/x.sh -f "$t/trace.awk" "$t/tr/trace.100" "$t/tr/trace.200" "$t/tr/trace.300" | sort)
eq cwd_inherited_or_unresolved $'E ok /rt/tools/x\nE ok /usr/bin/bash\nR miss ./tools/y' "$out"

# 4 a suite that fails is never a pass
row "suites/bad.sh${T}suites/bad.sh${T}data"
out=$(run suites/bad.sh); rc=$?
eq failing_suite_rc 1 "$rc"
eq failing_suite_out $'suite-inputs: suites/bad.sh: VERDICT=SUITE-FAILED exit=1 suite_exit=3 case=<none printed>\nFAIL suites/bad.sh: the suite exited 3 under strace, so its trace is incomplete (last output: )' "$out"

# 5 usage and row errors are exit 2, each with its own message
row "suites/idle.sh${T}suites/idle.sh"
out=$(run); eq no_args "64|suite-inputs-check: name a suite or pass --all" "$?|$out"
out=$(run suites/nope.sh); eq unknown_suite "64|suite-inputs-check: no row for suites/nope.sh in $tsv" "$?|$out"
row "suites/ok.sh${T}suites/ok.sh"$'\n'"suites/ok.sh${T}data"
out=$(run suites/ok.sh); eq duplicate_row "64|suite-inputs-check: $tsv:3: duplicate row for suites/ok.sh" "$?|$out"
row "suites/idle.sh${T}-bad"
out=$(run suites/idle.sh); eq dash_pathspec "64|suite-inputs-check: $tsv:2: pathspec starts with '-': -bad" "$?|$out"
row "suites/idle.sh"
out=$(run suites/idle.sh); eq one_column "64|suite-inputs-check: $tsv:2: a row needs a suite and at least one pathspec" "$?|$out"
row "suites/gone.sh${T}suites"
out=$(run suites/gone.sh); eq missing_suite_file "64|suite-inputs-check: the suite file suites/gone.sh does not exist under $r" "$?|$out"
row "suites/idle.sh${T}suites/idle.sh"
out=$(run --all suites/idle.sh); eq all_with_names "64|suite-inputs-check: --all takes no suite names" "$?|$out"
out=$(run --all); eq all_runs_every_row $'0|suite-inputs: suites/idle.sh: VERDICT=ok exit=0 reads=1\nok suites/idle.sh: 1 repo files read, all declared, 1 tools declared' "$?|$out"

# 6 strace missing: exit 2 with the reason, never a pass. Control: the same PATH plus strace passes.
bin=$t/bin; mkdir -p "$bin"
for c in bash git tr sort comm awk sed grep mktemp rm wc tail head cat cut dirname env sh uname id; do
  p=$(command -v "$c" 2>/dev/null) && [ -n "$p" ] && ln -s "$p" "$bin/$c"
done
row "suites/idle.sh${T}suites/idle.sh"
out=$(cd "$r" && PATH=$bin "$bin/bash" "$subject" --root "$r" suites/idle.sh 2>&1); rc=$?
eq no_strace "64|suite-inputs-check: strace is not installed: this check cannot run, and a check that cannot run never passes" "$rc|$out"
ln -s "$(command -v strace)" "$bin/strace"
out=$(cd "$r" && PATH=$bin "$bin/bash" "$subject" --root "$r" suites/idle.sh 2>&1); rc=$?
eq no_strace_control $'0|suite-inputs: suites/idle.sh: VERDICT=ok exit=0 reads=1\nok suites/idle.sh: 1 repo files read, all declared, 0 tools declared' "$rc|$out"

# 7 @plain-strace: a row that declares it is traced WITHOUT --seccomp-bpf (a multi-threaded toolchain dies with
# `ptrace(PTRACE_LISTEN): Input/output error` under it); every other row keeps the filter. A logging shim records argv.
fi
shim=$t/shim; mkdir -p "$shim"
if ((have_strace)); then realstrace=$(command -v strace); else realstrace=$shim/stub-strace; printf '#!/bin/sh\nexit 0\n' >"$realstrace"; chmod +x "$realstrace"; fi
printf '#!/bin/sh\necho "$*" >>"%s/argv"\nexec "%s" "$@"\n' "$shim" "$realstrace" >"$shim/strace"; chmod +x "$shim/strace"
if ((have_strace)); then
row "suites/idle.sh${T}suites/idle.sh"
: >"$shim/argv"; (cd "$r" && PATH=$shim:$PATH bash "$subject" --root "$r" suites/idle.sh >/dev/null 2>&1)
eq bpf_default_row "1" "$(grep -c -e '--seccomp-bpf' "$shim/argv")"
row "suites/idle.sh${T}suites/idle.sh${T}@plain-strace"
: >"$shim/argv"; out=$(cd "$r" && PATH=$shim:$PATH bash "$subject" --root "$r" suites/idle.sh 2>&1); rc=$?
eq plain_strace_row "0|0|1" "$rc|$(grep -c -e '--seccomp-bpf' "$shim/argv")|$(grep -c -e '-ff' "$shim/argv")"

fi
# 8 @untraceable:<date>:<reason>: the row is NOT traced (the shim sees no strace call), an UNTRACED line is printed and the run passes until the
# date; after it the row FAILS; a flag without a date or a reason, a malformed date, or a date past the 2026-12-26 cap is refused (exit 2).
U='@untraceable:2026-12-20:strace dies on go build'
row "suites/idle.sh${T}suites/idle.sh${T}${U}"
: >"$shim/argv"; out=$(cd "$r" && SUITE_INPUTS_TODAY=2026-12-12 PATH=$shim:$PATH bash "$subject" --root "$r" suites/idle.sh 2>&1); rc=$?
eq untraceable_row $'0|suite-inputs: suites/idle.sh: VERDICT=UNTRACED exit=0 until=2026-12-20\nUNTRACED suites/idle.sh until 2026-12-20: strace dies on go build|0' "$rc|$out|$(grep -c . "$shim/argv")"
out=$(cd "$r" && SUITE_INPUTS_TODAY=2026-12-20 bash "$subject" --root "$r" suites/idle.sh 2>&1); rc=$?
eq untraceable_last_day "0" "$rc"
out=$(cd "$r" && SUITE_INPUTS_TODAY=2026-12-21 bash "$subject" --root "$r" suites/idle.sh 2>&1); rc=$?
eq untraceable_expired $'3|suite-inputs: suites/idle.sh: VERDICT=EXPIRED-UNTRACEABLE exit=3 expired=2026-12-20\nFAIL suites/idle.sh: @untraceable expired on 2026-12-20 (strace dies on go build): trace it again or move the date with a new reason' "$rc|$out"
for c in "nodate|@untraceable" "noreason|@untraceable:2026-12-20" "emptyreason|@untraceable:2026-12-20:" "baddate|@untraceable:soon:why" "pastcap|@untraceable:2027-01-01:why"; do
  row "suites/idle.sh${T}suites/idle.sh${T}${c#*|}"
  out=$(cd "$r" && SUITE_INPUTS_TODAY=2026-12-12 bash "$subject" --root "$r" suites/idle.sh 2>&1); rc=$?
  eq "untraceable_refused_${c%%|*}" "64" "$rc"
done

# 9 @warm-go: the suite runs once UNTRACED and once traced, both against ONE private GOCACHE (the traced run hits the cache the
# warm run filled, so no compile fan-out races strace's group-stop handling); a row without the flag runs once, on the caller's GOCACHE.
if ((have_strace)); then
printf '#!/usr/bin/env bash\necho "${GOCACHE:-unset}" >>"$GCLOG"\nexit 0\n' >"$r/suites/gc.sh"
row "suites/gc.sh${T}suites/gc.sh${T}@warm-go"
: >"$t/gclog"; out=$(cd "$r" && GCLOG=$t/gclog bash "$subject" --root "$r" suites/gc.sh 2>&1); rc=$?
eq warm_go_row "0|2|1|0" "$rc|$(grep -c . "$t/gclog")|$(sort -u "$t/gclog" | grep -c .)|$(grep -c '^unset$' "$t/gclog")"
row "suites/gc.sh${T}suites/gc.sh"
: >"$t/gclog"; out=$(cd "$r" && GCLOG=$t/gclog bash "$subject" --root "$r" suites/gc.sh 2>&1); rc=$?
eq warm_go_absent "0|1|1" "$rc|$(grep -c . "$t/gclog")|$(grep -c '^unset$' "$t/gclog")"
fi

# 10 TRACE-FAULT: strace ITSELF reporting `ptrace(PTRACE_...): Input/output error` is the tracer's fault, not the suite's: the row prints TRACE-FAULT
# and exits 0 (never "ok": its inputs stay unverified); the 3rd fault in a row (the ledger's last 2 entries for the row are faults) FAILs; an `ok`
# entry resets the streak; any other non-zero exit stays a FAIL. A stub strace stands in, so the cases run on a host without strace too.
fb=$t/faultbin; mkdir -p "$fb"
printf '#!/bin/sh\necho "strace: ptrace(PTRACE_LISTEN,pid:7,sig:0): Input/output error" >&2\nexit 1\n' >"$fb/strace"; chmod +x "$fb/strace"
row "suites/idle.sh${T}suites/idle.sh"
led=$t/faults.tsv; rm -f "$led"
runf() { (cd "$r" && SUITE_INPUTS_FAULT_LEDGER=$led SUITE_INPUTS_RUN_ID=$1 PATH=$2:$PATH bash "$subject" --root "$r" suites/idle.sh 2>&1); }
out=$(runf r1 "$fb"); rc=$?
eq trace_fault_no_ledger "0|1|0" "$rc|$(printf '%s\n' "$out" | grep -c '^TRACE-FAULT suites/idle.sh')|$([ -e "$led" ] && echo 1 || echo 0)"
: >"$led"
out=$(runf r1 "$fb"); rc=$?
eq trace_fault_first "0|1|1" "$rc|$(printf '%s\n' "$out" | grep -c '^TRACE-FAULT suites/idle.sh')|$(grep -c TRACE-FAULT "$led")"
out=$(runf r2 "$fb"); rc=$?
eq trace_fault_second "0|2" "$rc|$(grep -c TRACE-FAULT "$led")"
out=$(runf r3 "$fb"); rc=$?
eq trace_fault_third_fails "3|1|3" "$rc|$(printf '%s\n' "$out" | grep -c '^FAIL suites/idle.sh: TRACE-FAULT again (3 in a row')|$(grep -c TRACE-FAULT "$led")"
printf 'r1\tsuites/idle.sh\tTRACE-FAULT\nr2\tsuites/idle.sh\tTRACE-FAULT\nr3\tsuites/idle.sh\tok\nr4\tother.sh\tTRACE-FAULT\n' >"$led"
out=$(runf r5 "$fb"); rc=$?
eq trace_fault_reset_by_ok "0" "$rc"
printf 'r1\tother.sh\tTRACE-FAULT\nr2\tother.sh\tTRACE-FAULT\n' >"$led"
out=$(runf r5 "$fb"); rc=$?
eq trace_fault_streak_is_per_row "0" "$rc"
if ((have_strace)); then
printf '#!/usr/bin/env bash\nexit 3\n' >"$r/suites/fails.sh"
row "suites/fails.sh${T}suites/fails.sh"
: >"$led"
out=$(cd "$r" && SUITE_INPUTS_FAULT_LEDGER=$led bash "$subject" --root "$r" suites/fails.sh 2>&1); rc=$?
eq tracee_failure_still_fails "1|1|0" "$rc|$(printf '%s\n' "$out" | grep -c '^FAIL suites/fails.sh: the suite exited 3 under strace')|$(grep -c . "$led")"
fi

# 11 one exit code per verdict class, and ONE summary line first (`suite-inputs: <row>: VERDICT=<class> exit=<code> ...`): a reader of the exit
# code must never guess which failure it was (a suite that failed and an undeclared tool both used to be 1). The classes and their codes are
# documented in the script header; the mutation that collapses them all to 1 turns every case below RED.
if ((have_strace)); then
printf '#!/usr/bin/env bash\necho "FAIL my_case_name: boom"\necho "FAIL second_case: boom"\nexit 1\n' >"$r/suites/named.sh"
row "suites/named.sh${T}suites/named.sh"
out=$(run suites/named.sh); rc=$?
eq verdict_suite_failed_code_and_line "1|suite-inputs: suites/named.sh: VERDICT=SUITE-FAILED exit=1 suite_exit=1 case=FAIL my_case_name: boom" "$rc|$(printf '%s\n' "$out" | head -1)"
row "suites/tool.sh${T}suites/tool.sh${T}data"
out=$(run suites/tool.sh); rc=$?
eq verdict_undeclared_tool_code_and_line "2|suite-inputs: suites/tool.sh: VERDICT=UNDECLARED-TOOL exit=2 undeclared_reads=0 undeclared_tools=1" "$rc|$(printf '%s\n' "$out" | head -1)"
row "suites/ok.sh${T}suites/ok.sh${T}lib${T}tools"
out=$(run suites/ok.sh); rc=$?
eq verdict_undeclared_read_code_and_line "2|suite-inputs: suites/ok.sh: VERDICT=UNDECLARED-READ exit=2 undeclared_reads=1 undeclared_tools=0" "$rc|$(printf '%s\n' "$out" | head -1)"
row "suites/ok.sh${T}suites/ok.sh${T}data${T}lib${T}tools"
out=$(run suites/ok.sh); rc=$?
eq verdict_ok_code_and_line "0|suite-inputs: suites/ok.sh: VERDICT=ok exit=0 reads=4" "$rc|$(printf '%s\n' "$out" | head -1)"
# several rows: every row has its own summary line, the exit is the highest code (undeclared 2 beats suite-failed 1)
printf '@tools%stool:bash%stool:cat\nsuites/named.sh%ssuites/named.sh\nsuites/ok.sh%ssuites/ok.sh%slib%stools\n' "$T" "$T" "$T" "$T" "$T" "$T" >"$tsv"
out=$(run suites/named.sh suites/ok.sh); rc=$?
eq verdict_highest_code_wins "2|2|SUITE-FAILED,UNDECLARED-READ" "$rc|$(printf '%s\n' "$out" | grep -c '^suite-inputs: ')|$(printf '%s\n' "$out" | sed -n 's/^suite-inputs: [^ ]*: VERDICT=\([A-Z-]*\) .*/\1/p' | paste -sd, -)"
fi
row "suites/idle.sh${T}suites/idle.sh"
led=$t/faults2.tsv; : >"$led"
out=$(runf r1 "$fb"); rc=$?
eq verdict_trace_fault_code_and_line "0|suite-inputs: suites/idle.sh: VERDICT=TRACE-FAULT exit=0 in_a_row=1" "$rc|$(printf '%s\n' "$out" | head -1)"
printf 'r1\tsuites/idle.sh\tTRACE-FAULT\nr2\tsuites/idle.sh\tTRACE-FAULT\n' >"$led"
out=$(runf r3 "$fb"); rc=$?
eq verdict_trace_fault_limit_code_and_line "3|suite-inputs: suites/idle.sh: VERDICT=TRACE-FAULT-LIMIT exit=3 in_a_row=3" "$rc|$(printf '%s\n' "$out" | head -1)"

echo "$ok ok, $bad failed"
((bad == 0)) || exit 1
exit 0
