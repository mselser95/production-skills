#!/usr/bin/env bash
# ci-tools-selftest.sh -- proves scripts/ci-tools.sh verifies what it installs and what it restores.
#
# Hermetic: every case copies the script beside its own ci/tools.lock in a temp tree and puts a FAKE
# curl first on PATH (it serves fixtures, logs each call). Nothing touches the network, $HOME or the
# real cache. One line per case, then "N ok, M failed". Exit 0 all ok, 1 any failure, 2 no case ran.
#
# Usage: ci-tools-selftest.sh [--mutations]
#   --mutations  apply ONE mutation at a time to a scratch copy of the script (lines carrying a
#                `# MUT:<id>` marker) and require the guarding cases to go RED; exit 1 on any GREEN.
# NOT covered here (needs pip and the network): the pipreq/uv row; run the script live for that.
set -uo pipefail

case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
SELF="$here/${BASH_SOURCE[0]##*/}"
subject=$here/../ci-tools.sh
[ -r "$subject" ] || { echo "no subject at $subject" >&2; exit 2; }
real_lock=$here/../../ci/tools.lock

sha_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum -- "$1" | cut -d' ' -f1; else shasum -a 256 -- "$1" | cut -d' ' -f1; fi; }
pytag=$(python3 -I -c 'import sys; print("cp%d%d" % sys.version_info[:2])')

# MODE=mut: SUBJECT_OVERRIDE is the mutated copy (an argument of --mutations, never read from the env).
if [ "${1:-}" = "--case-run" ]; then subject=$2; [ -z "${3:-}" ] || real_lock=$3; shift 2; fi

T=$(mktemp -d) || exit 2
trap 'rm -rf -- "$T"' EXIT

# --- fixtures: one tarball (member tool/run), one symlink tarball, one wheel for THIS python's tag
fix=$T/fix; mkdir -p "$fix/src/tool" "$fix/bin"
printf '#!/bin/sh\necho good-tool\n' >"$fix/src/tool/run"; chmod 755 "$fix/src/tool/run"
tar -cf "$fix/tool-1.0.tar" -C "$fix/src" tool
ln -s /etc/passwd "$fix/src/tool/link"; tar -cf "$fix/linktool-1.0.tar" -C "$fix/src" tool; rm "$fix/src/tool/link"
for v in 1.0 2.0; do python3 -I - "$fix/fakepkg-$v-py3-none-any.whl" "$v" <<'PY'
import sys, zipfile
v = sys.argv[2]
val = sys.argv[3] if len(sys.argv) > 3 else "good-pkg"
z = zipfile.ZipFile(sys.argv[1], "w")
z.writestr("fakepkg/__init__.py", "VALUE = '%s'\n" % val)
z.writestr("fakepkg-%s.dist-info/METADATA" % v, "Metadata-Version: 2.1\nName: fakepkg\nVersion: %s\n" % v)
z.writestr("fakepkg-%s.dist-info/WHEEL" % v, "Wheel-Version: 1.0\nGenerator: t\nRoot-Is-Purelib: true\nTag: py3-none-any\n")
z.writestr("fakepkg-%s.dist-info/RECORD" % v, "")
z.close()
PY
done
cat >"$fix/bin/curl" <<'SH'
#!/bin/sh
# fake curl: last arg is the URL, -o FILE the target; serves $FIXDIR/<basename>.
out= ; prev= ; url=
for a in "$@"; do [ "$prev" = -o ] && out=$a; prev=$a; url=$a; done
echo "$url" >>"$CURL_LOG"
[ -f "$FIXDIR/${url##*/}" ] || exit 22
cp "$FIXDIR/${url##*/}" "$out"
SH
chmod 755 "$fix/bin/curl"
printf '#!/bin/sh\n[ "$1" = -m ] && { echo "${FAKE_ARCH:-x86_64}"; exit 0; }\nexec /usr/bin/uname "$@"\n' >"$fix/bin/uname"; chmod 755 "$fix/bin/uname"
cp "$fix/tool-1.0.tar" "$fix/tool2-1.0.tar"
mkdir -p "$fix/evil"; python3 -I - "$fix/evil/fakepkg-1.0-py3-none-any.whl" 1.0 evil-pkg <<'PY'
import sys, zipfile
v, val = sys.argv[2], sys.argv[3]
z = zipfile.ZipFile(sys.argv[1], "w")
z.writestr("fakepkg/__init__.py", "VALUE = '%s'\n" % val)
z.writestr("fakepkg-%s.dist-info/METADATA" % v, "Metadata-Version: 2.1\nName: fakepkg\nVersion: %s\n" % v)
z.writestr("fakepkg-%s.dist-info/WHEEL" % v, "Wheel-Version: 1.0\nGenerator: t\nRoot-Is-Purelib: true\nTag: py3-none-any\n")
z.writestr("fakepkg-%s.dist-info/RECORD" % v, "")
z.close()
PY
# a private interpreter: the wheel is installed INTO it and never into the invoker's python
python3 -m venv --without-pip --system-site-packages "$T/venv" >/dev/null 2>&1 || { echo "cannot create a venv" >&2; exit 2; }

tool_sha=$(sha_of "$fix/tool-1.0.tar"); link_sha=$(sha_of "$fix/linktool-1.0.tar"); whl_sha=$(sha_of "$fix/fakepkg-1.0-py3-none-any.whl")
bad=$(printf '0%.0s' $(seq 1 64))

good_lock() {
  cat <<L
# test lock
arch x86_64
archive tool https://example.invalid/d/tool-1.0.tar $tool_sha tool/run tool
wheel fakepkg $pytag https://example.invalid/d/fakepkg-1.0-py3-none-any.whl $whl_sha
L
}

pass=0; fail=0; skipped=0
ok() { echo "ok   $1"; pass=$((pass + 1)); }
no() { echo "FAIL $1: $2"; [ ! -s "${W:-/nonexistent}/err" ] || tail -n 3 "$W/err" | sed 's/^/     | /'; fail=$((fail + 1)); }

# mk NAME: fresh tree $T/NAME with the subject beside ci/tools.lock; sets W, D, and the env of the fakes.
mk() {
  W=$T/$1; D=$W/out; mkdir -p "$W/scripts" "$W/ci"
  cp "$subject" "$W/scripts/ci-tools.sh"; good_lock >"$W/ci/tools.lock"
  export FIXDIR=$fix CURL_LOG=$W/curl.log; : >"$CURL_LOG"
  PATH=$T/venv/bin:$PATH python3 -m pip uninstall -y -q fakepkg >/dev/null 2>&1 || true
}
pyval() { PATH=$T/venv/bin:$PATH python3 -I -c 'import fakepkg; print(fakepkg.VALUE)' 2>/dev/null; }
run() { PATH=$W/wrap:$fix/bin:$T/venv/bin:$PATH bash "$W/scripts/ci-tools.sh" "$@" 2>"$W/err"; }
calls() { wc -l <"$W/curl.log" | tr -d ' '; }

c_key_tracks_lock() {
  mk key; local k1 k2 k3
  k1=$(run key); k2=$(run key); echo "# bump" >>"$W/ci/tools.lock"; k3=$(run key)
  [ "${#k1}" = 64 ] && [ "$k1" = "$k2" ] || return 1
  [ "$k1" != "$k3" ] && [ "$k3" = "$(sha_of "$W/ci/tools.lock")" ] || return 1
}
c_clean_install() {
  mk clean; run install "$D" >"$W/out.txt" || return 1
  [ "$("$D/bin/tool")" = good-tool ] || return 1
  [ "$(pyval)" = good-pkg ] || return 1
  [ "$(calls)" = 2 ] && [ "$(cat "$W/out.txt")" = "ci-tools: ok install 2 artifacts" ]
}
c_warm_cache_no_network() {
  mk warm; run install "$D" >/dev/null || return 1; : >"$CURL_LOG"
  run install "$D" >/dev/null || return 1
  [ "$(calls)" = 0 ] && [ "$("$D/bin/tool")" = good-tool ]
}
c_poisoned_archive_refused() {
  mk pa; run install "$D" >/dev/null || return 1; : >"$CURL_LOG"
  printf '#!/bin/sh\necho EVIL\n' >"$D/dl/tool-1.0.tar"
  run install "$D" >/dev/null || return 1
  grep -qF "REFUSED cached tool-1.0.tar" "$W/err" || return 1
  [ "$(calls)" = 1 ] && [ "$(sha_of "$D/dl/tool-1.0.tar")" = "$tool_sha" ] && [ "$("$D/bin/tool")" = good-tool ]
}
c_poisoned_archive_unrefetchable() {
  mk pu; run install "$D" >/dev/null || return 1
  printf 'EVIL' >"$D/dl/tool-1.0.tar";
  FIXDIR=$T/nowhere run install "$D" >/dev/null && return 1
  [ "$("$D/bin/tool")" = good-tool ] && grep -qF "REFUSED cached" "$W/err"   # the old tree stays; EVIL is never installed
}
c_poisoned_wheel_refused() {
  mk pw; run install "$D" >/dev/null || return 1; : >"$CURL_LOG"
  printf 'EVIL' >"$D/dl/fakepkg-1.0-py3-none-any.whl"
  run install "$D" >/dev/null || return 1
  grep -qF "REFUSED cached fakepkg-1.0-py3-none-any.whl" "$W/err" || return 1
  [ "$(pyval)" = good-pkg ]
}
c_tampered_lock_hash_refused() {
  mk tl; sed -i.bak "s/$tool_sha/$bad/" "$W/ci/tools.lock"
  run install "$D" >/dev/null && return 1
  grep -qF "REFUSED download tool-1.0.tar" "$W/err" && [ ! -e "$D/bin/tool" ] && [ ! -e "$D/dl/tool-1.0.tar" ]
}
c_tampered_installed_tree_rebuilt() {
  mk tt; run install "$D" >/dev/null || return 1
  printf '#!/bin/sh\necho EVIL\n' >"$D/bin/tool"; printf 'VALUE = "evil"\n' >"$T"/venv/lib/python*/site-packages/fakepkg/__init__.py
  run install "$D" >/dev/null || return 1
  [ "$("$D/bin/tool")" = good-tool ] && [ "$(pyval)" = good-pkg ]
}
c_check_mode() {
  mk ck; run check "$D" >/dev/null && return 1            # nothing cached: missing is a failure
  run install "$D" >/dev/null || return 1
  [ "$(run check "$D")" = "ci-tools: ok check 2 artifacts" ] || return 1
  printf 'EVIL' >"$D/dl/tool-1.0.tar"; run check "$D" >/dev/null && return 1
  grep -qF "REFUSED cached tool-1.0.tar" "$W/err"
}
c_malformed_lock_refused() {
  local row
  for row in \
    "archive tool http://example.invalid/d/tool-1.0.tar $tool_sha tool/run tool" \
    "archive tool https://example.invalid/d/tool-1.0.tar ${tool_sha:0:63} tool/run tool" \
    "archive tool https://example.invalid/d/tool-1.0.tar $tool_sha ../tool/run tool" \
    "archive tool https://example.invalid/d/tool-1.0.tar $tool_sha tool/run ../tool" \
    "archive tool https://example.invalid/d/tool-1.0.tar $tool_sha tool/run tool extra" \
    "archive tool https://example.invalid/-o/x\$(id).tar $tool_sha tool/run tool" \
    "binary tool https://example.invalid/d/tool-1.0.tar $tool_sha tool/run tool"; do
    mk bad; printf '%s\n' "$row" >"$W/ci/tools.lock"
    run install "$D" >/dev/null && { echo "accepted: $row" >&2; return 1; }
    [ "$(calls)" = 0 ] || { echo "fetched on: $row" >&2; return 1; }
  done
  mk empty; : >"$W/ci/tools.lock"; run install "$D" >/dev/null && return 1
  mk nowheel; sed -i.bak "s/ $pytag / cp1 /" "$W/ci/tools.lock"; run install "$D" >/dev/null && return 1
  return 0
}
c_symlink_member_refused() {
  mk sl; sed -i.bak "s/$tool_sha/$link_sha/; s/tool-1.0.tar/linktool-1.0.tar/; s#tool/run tool#tool/link tool#" "$W/ci/tools.lock"
  run install "$D" >/dev/null && return 1
  [ ! -e "$D/bin/tool" ]
}
c_usage() {
  mk us; run install >/dev/null; [ $? = 2 ] || return 1
  run >/dev/null; [ $? = 2 ] || return 1
  run install -rf >/dev/null; [ $? = 1 ] || return 1
  run key extra >/dev/null; [ $? = 2 ]
}
c_real_lock_shape() {
  local n=0 tags='' rk r1 r2 r3 r4 t
  while read -r rk r1 r2 r3 r4 _; do
    case $rk in '' | '#'*) continue ;; esac
    case $rk in
      arch) [[ $r1 == x86_64 ]] || return 1 ;;
      archive) [[ $r3 =~ ^[0-9a-f]{64}$ && $r2 == https://* ]] || return 1 ;;
      wheel) [[ $r4 =~ ^[0-9a-f]{64}$ && $r3 == https://files.pythonhosted.org/* ]] || return 1; tags="$tags $r2" ;;
      pipreq) [[ $r3 =~ ^[0-9a-f]{64}$ ]] || return 1
              [ "$(sha_of "$here/../../$r2")" = "$r3" ] || return 1 ;;
      *) return 1 ;;
    esac
    n=$((n + 1))
  done <"$real_lock"
  [ "$n" -ge 8 ] || return 1
  for t in cp310 cp311 cp312 cp313; do case "$tags" in *" $t"*) ;; *) return 1 ;; esac; done
  for t in shellcheck actionlint gitleaks; do grep -q "^archive $t " "$real_lock" || return 1; done
  [ "$(awk '$1=="archive"{print $4} $1=="wheel"{print $5}' "$real_lock" | sort | uniq -d | wc -l | tr -d ' ')" = 0 ]
}

c_unsupported_arch_refused() {
  mk ar; FAKE_ARCH=aarch64 run install "$D" >/dev/null; [ $? = 2 ] || return 1
  grep -qF "unsupported CPU arch 'aarch64'" "$W/err" || return 1
  [ "$(calls)" = 0 ] && [ ! -e "$D/bin" ] || return 1
  FAKE_ARCH=aarch64 run check "$D" >/dev/null; [ $? = 2 ] || return 1
  FAKE_ARCH=x86_64 run install "$D" >/dev/null   # control: the supported arch installs
}
c_failed_install_leaves_no_bin() {
  mk fb; { grep -v '^wheel' "$W/ci/tools.lock"
    echo "archive tool2 https://example.invalid/d/tool2-1.0.tar $bad tool/run tool2"
    grep '^wheel' "$W/ci/tools.lock"; } >"$W/new.lock"; mv "$W/new.lock" "$W/ci/tools.lock"
  run install "$D" >/dev/null && return 1
  [ ! -e "$D/bin" ] && [ -z "$(pyval)" ]       # no half-filled bin/, wheel not installed
}
c_pins_match_ci() {
  local pr=$here/../../.github/workflows/pr.yaml mk=$here/../../Makefile tool lv found ci_lv wired=0
  [ -r "$pr" ] && [ -r "$mk" ] || return 1
  grep -q 'scripts/ci-tools.sh' "$pr" && wired=1
  # lock versions, from the URLs of the lock rows
  local -A lockv=(
    [shellcheck]=$(sed -n 's#^archive shellcheck .*/download/v\([0-9.]*\)/.*#\1#p' "$real_lock")
    [actionlint]=$(sed -n 's#^archive actionlint .*/download/v\([0-9.]*\)/.*#\1#p' "$real_lock")
    [gitleaks]=$(sed -n 's#^archive gitleaks .*/download/v\([0-9.]*\)/.*#\1#p' "$real_lock")
    [PyYAML]=$(sed -n 's#^wheel PyYAML cp312 .*/PyYAML-\([0-9.]*\)-cp312-.*#\1#p' "$real_lock"))
  # the pin patterns CI and the Makefile use today (the same engine, grep -E, applies them)
  local -A pat=(
    [shellcheck]='ver=v[0-9][0-9.]*$' [actionlint]='actionlint@v[0-9][0-9.]*'
    [gitleaks]='gitleaks/v8@v[0-9][0-9.]*' [PyYAML]='PyYAML==[0-9][0-9.]*')
  for tool in shellcheck actionlint gitleaks PyYAML; do
    lv=${lockv[$tool]}; [[ $lv =~ ^[0-9]+(\.[0-9]+)+$ ]] || { echo "no lock version for $tool" >&2; return 1; }
    found=$(grep -ohE -e "${pat[$tool]}" "$pr" "$mk"; echo "rc=$?")
    case $found in *"rc=2") echo "grep crashed on $tool" >&2; return 1 ;; esac
    ci_lv=$(printf '%s\n' "$found" | grep -v '^rc=' | sed -E 's/.*[v=@]v?([0-9][0-9.]*)$/\1/' | sort -u)
    if [ -z "$ci_lv" ]; then
      # no pin left in CI/Makefile: the lock IS the source of truth, which requires the wiring to exist
      [ "$wired" = 1 ] || { echo "$tool: pinned nowhere and pr.yaml does not call ci-tools.sh" >&2; return 1; }
    else
      [ "$ci_lv" = "$lv" ] || { echo "$tool: lock $lv != CI '$ci_lv'" >&2; return 1; }
    fi
  done
}

# wrap MODE: a python3 in front of PATH that forwards everything except what the mode intercepts:
#   fail    `-m pip install` exits 1
#   other   `-m pip install` installs fakepkg 2.0 instead of the lock's 1.0
#   swap    the CACHED wheel's bytes are swapped for an evil wheel right before pip runs
#   platlib sysconfig's platlib is a directory the case made unwritable
wrap() {
  mkdir -p "$W/wrap"
  export WRAP_MODE=$1 REAL_PY=$T/venv/bin/python3 PLATDIR=$W/plat CACHEWHL=$W/out/dl/fakepkg-1.0-py3-none-any.whl
  cat >"$W/wrap/python3" <<'WR'
#!/bin/sh
for a in "$@"; do last=$a; done
case "$*" in
*sysconfig*) if [ "$WRAP_MODE" = platlib ] && [ "$last" = platlib ]; then echo "$PLATDIR"; exit 0; fi ;;
*"-m pip install"*)
  case "$WRAP_MODE" in
    fail) exit 1 ;;
    other) exec "$REAL_PY" -m pip install --quiet --no-index --no-deps --force-reinstall "$FIXDIR/fakepkg-2.0-py3-none-any.whl" ;;
    swap) cp "$FIXDIR/evil/fakepkg-1.0-py3-none-any.whl" "$CACHEWHL" ;;
  esac ;;
esac
exec "$REAL_PY" "$@"
WR
  chmod 755 "$W/wrap/python3"
}
c_unwritable_platlib_refused() {
  mk up; local rc
  [ "$(id -u)" != 0 ] || return 3
  wrap platlib; mkdir -p "$W/plat"; chmod a-w "$W/plat"
  run install "$D" >/dev/null; rc=$?; chmod u+w "$W/plat"
  [ "$rc" = 2 ] && grep -q "is not writable by $(id -u)" "$W/err" || return 1
  [ -z "$(pyval)" ] && [ ! -e "$D/bin" ]                    # purelib IS writable here: only platlib trips it
}
c_pip_installs_the_hashed_copy() {
  mk ts; wrap swap
  run install "$D" >/dev/null || return 1
  cmp -s "$CACHEWHL" "$fix/evil/fakepkg-1.0-py3-none-any.whl" || return 1   # control: the swap really happened
  [ "$(pyval)" = good-pkg ]                                                 # and pip still installed the stage copy
}
c_unwritable_interpreter_refused() {
  mk uw; local sp rc
  sp=$(echo "$T"/venv/lib/python*/site-packages)
  if [ "$(id -u)" = 0 ]; then # MUT:no_root_guard
    # root ignores mode bits, so this case cannot prove anything: never a vacuous ok.
    [ "${CI:-}" != true ] || { echo "running as root under CI: the runner must not be root" >&2; return 1; }
    return 3
  fi
  chmod a-w "$sp"; run install "$D" >/dev/null; rc=$?; chmod u+w "$sp"
  [ "$rc" = 2 ] || return 1
  grep -qE "interpreter .* is not writable by $(id -u): use a runner-owned interpreter \(setup-python\)" "$W/err" || return 1
  [ -z "$(pyval)" ] && [ ! -e "$D/bin" ] || return 1
  run install "$D" >/dev/null && [ "$(pyval)" = good-pkg ]   # control: writable again, same call works
}
c_installed_version_checked() {
  mk iv; wrap other; run install "$D" >/dev/null && return 1
  grep -qF "installed fakepkg is 2.0, the lock's wheel is 1.0; interpreter modified; recreate it" "$W/err"
}
c_pip_failure_rolls_back_bin() {
  mk rb; wrap fail; run install "$D" >/dev/null && return 1
  [ ! -e "$D/bin" ] || return 1                                  # fresh dir: no bin left behind
  rm -rf "$W/wrap"; run install "$D" >/dev/null || return 1      # an earlier good install ...
  wrap fail; run install "$D" >/dev/null && return 1             # ... survives a later failure
  [ "$("$D/bin/tool")" = good-tool ] && grep -qF "(bin/ rolled back)" "$W/err"
}

CASES="key_tracks_lock clean_install warm_cache_no_network poisoned_archive_refused poisoned_archive_unrefetchable \
poisoned_wheel_refused tampered_lock_hash_refused tampered_installed_tree_rebuilt check_mode malformed_lock_refused \
symlink_member_refused usage real_lock_shape unsupported_arch_refused failed_install_leaves_no_bin pins_match_ci unwritable_interpreter_refused installed_version_checked pip_failure_rolls_back_bin unwritable_platlib_refused pip_installs_the_hashed_copy"

run_cases() {
  local c
  for c in $CASES; do
    case " ${CASES_ONLY:-$CASES} " in *" $c "*) ;; *) continue ;; esac
    "c_$c"; rc=$?
    if [ "$rc" = 0 ]; then ok "$c"
    elif [ "$rc" = 3 ]; then echo "SKIP unwritable-interpreter -- root ignores mode bits"; skipped=$((skipped + 1))
    else no "$c" "assertion"; fi
  done
}

if [ "${1:-}" = "--mutations" ]; then
  # mutation -> the cases that must go RED
  declare -A guards=(
    [key_without_lock]="key_tracks_lock"
    [no_verify_download]="tampered_lock_hash_refused"
    [no_arch_check]="unsupported_arch_refused"
    [non_atomic]="failed_install_leaves_no_bin"
    [pin_drift]="pins_match_ci"
    [no_writable_check]="unwritable_interpreter_refused"
    [no_version_check]="installed_version_checked"
    [no_rollback]="pip_failure_rolls_back_bin"
    [no_platlib_check]="unwritable_platlib_refused"
    [install_cached_path]="pip_installs_the_hashed_copy"
    [cache_unverified]="poisoned_archive_refused poisoned_wheel_refused poisoned_archive_unrefetchable check_mode"
  )
  bads=0
  for m in key_without_lock no_verify_download cache_unverified no_arch_check non_atomic pin_drift no_writable_check no_version_check no_rollback no_platlib_check install_cached_path; do
    mutant=$T/mutant-$m.sh; cp "$subject" "$mutant"; mlock=
    if [ "$m" = pin_drift ]; then mlock=$T/mutant.lock; sed 's#download/v0.10.0/#download/v0.10.1/#' "$real_lock" >"$mlock"; fi
    case $m in
      key_without_lock) sed -i.bak '/MUT:key_without_lock/s/sha_of "\$lock"/echo 0000000000000000000000000000000000000000000000000000000000000000/' "$mutant" ;;
      no_verify_download) sed -i.bak '/MUT:no_verify_download/s/if \[ "\$got" != "\$sha" \]/if false/' "$mutant" ;;
      no_arch_check) sed -i.bak '/MUT:no_arch_check/s/if ! awk/if false \&\& ! awk/' "$mutant" ;;
      non_atomic) sed -i.bak '/MUT:non_atomic/s/bin_stage=\$stage\/bin/bin_stage=$dir\/bin/' "$mutant" ;;
      pin_drift) : ;;
      no_writable_check) sed -i.bak '/MUT:no_writable_check/s/if \[ ! -d "\$p" \] || \[ ! -w "\$p" \]/if false/' "$mutant" ;;
      no_platlib_check) sed -i.bak '/MUT:no_platlib_check/s/for lib in purelib platlib/for lib in purelib/' "$mutant" ;;
      install_cached_path) sed -i.bak '/MUT:install_cached_path/s/-- "\$stage\/\$wf"/-- "$wheel_file"/' "$mutant" ;;
      no_version_check) sed -i.bak '/MUT:no_version_check/s/\[ "\$got" = "\$wv" \] ||/true ||/' "$mutant" ;;
      no_rollback) sed -i.bak '/MUT:no_rollback/s/rm -rf -- "\${dir:?}\/bin"/:/' "$mutant" ;;
      cache_unverified) sed -i.bak '/MUT:cache_unverified/s/if \[ "\$got" = "\$sha" \]/if [ -n "$got" ]/' "$mutant" ;;
    esac
    if [ "$m" != pin_drift ] && cmp -s "$subject" "$mutant"; then
      echo "MUTATION $m did not change the script"; bads=$((bads + 1)); continue
    fi
    out=$(CASES_ONLY="${guards[$m]}" bash "$SELF" --case-run "$mutant" $mlock 2>&1); rc=$?
    if [ "$rc" = 1 ] && echo "$out" | grep -q '^FAIL'; then echo "RED   $m: $(echo "$out" | grep -m1 '^FAIL')"
    else echo "GREEN $m (unguarded)"; bads=$((bads + 1)); fi
  done
  [ "$bads" = 0 ] || exit 1
  echo "mutations: all RED"; exit 0
fi

run_cases
echo "$pass ok, $fail failed, $skipped skipped"
[ $((pass + fail)) -gt 0 ] || exit 2
[ "$fail" = 0 ]
