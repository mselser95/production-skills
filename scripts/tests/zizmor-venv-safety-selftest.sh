#!/usr/bin/env bash
# zizmor-venv-safety-selftest.sh -- scripts/zizmor-check.sh builds and EXECUTES a venv, so its default location is per-user
# (${XDG_CACHE_HOME:-$HOME/.cache}/production-skills/zizmor-venv-<v>, 0700) and the venv dir is refused when it is a symlink, or
# group/world-writable (also under $ZIZMOR_VENV). Stub python3, fake HOME/XDG, no network, no real zizmor.
# provenance: candidate  ttl: 2027-06-30  pinning: false
# shellcheck disable=SC2016
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd)
S="$(mktemp -d "${TMPDIR:-/tmp}/zvenv.XXXXXX")"; trap 'rm -rf "$S"' EXIT
cd "$S" || exit 2
chk="${ZV_CHECK:-$root/scripts/zizmor-check.sh}"
want=$(sed -n 's/^zizmor==\([0-9][0-9.]*\).*/\1/p' "$root/ci/zizmor-requirements.txt" | head -n1)
ok=0 fail=0
mkdir -p "$S/stub" "$S/wf"
cat >"$S/stub/python3" <<STUB
#!/usr/bin/env bash
if [[ "\$1 \$2" == "-m venv" ]]; then
  ( umask ) >>"$S/umask"; mkdir -p "\$3/bin"; echo "home = /usr/bin" >"\$3/pyvenv.cfg"; chmod 777 "\$3"; echo built >>"$S/built"
  printf '#!/bin/sh\n[ "\$1" = --version ] && echo "zizmor $want" && exit 0\necho ran >>"$S/ran"\necho "[]"\n' >"\$3/bin/zizmor"
  printf '#!/bin/sh\nexit 0\n' >"\$3/bin/pip"; chmod +x "\$3/bin/zizmor" "\$3/bin/pip"; exit 0
fi
exec /usr/bin/python3 "\$@"
STUB
chmod +x "$S/stub/python3"
printf 'name: w\non: pull_request\npermissions: {}\njobs: {}\n' >"$S/wf/w.yaml"
run() { # env... ; resets markers, runs chk with a hermetic PATH
  rm -f "$S/built" "$S/ran" "$S/o" "$S/umask"
  env -i PATH="$S/stub:/usr/bin:/bin" HOME="$S/home" TMPDIR="$S" "$@" bash -c 'umask "$1"; shift; exec bash "$@"' _ "${UM:-022}" "$chk" "$S/wf" >"$S/o" 2>&1; rc=$?
}
chk_case() { # name cond
  if eval "$2"; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL $1 (rc=$rc)"; cat "$S/o"; fi
}
fresh() { rm -rf "${S:?}/home" "${S:?}/xdg"; mkdir -p "$S/home"; }
cdir() { echo "$S/home/.cache/production-skills"; }

# normal: default path under fake HOME, created 0700, used (stub zizmor ran), nothing in $TMPDIR/zizmor-venv-*
fresh; run
chk_case normal-built "[[ -f $S/built && -x $(cdir)/zizmor-venv-$want/bin/zizmor ]]"
chk_case normal-ran "[[ -f $S/ran ]]"
chk_case normal-mode "[[ \$(stat -c %a $(cdir) 2>/dev/null || stat -f %Lp $(cdir)) == 700 ]]"
chk_case normal-not-tmp "[[ ! -e $S/zizmor-venv-$want ]]"
# XDG_CACHE_HOME wins over HOME
fresh; run XDG_CACHE_HOME="$S/xdg"
chk_case xdg-used "[[ -x $S/xdg/production-skills/zizmor-venv-$want/bin/zizmor && ! -e $S/home/.cache ]]"
# symlinked venv dir -> refused, nothing built or executed, target untouched
fresh; mkdir -p "$S/evil/bin" "$(cdir)"; chmod 700 "$(cdir)"; ln -s "$S/evil" "$(cdir)/zizmor-venv-$want"
printf '#!/bin/sh\necho "zizmor %s"\necho pwned >>%s/ran\n' "$want" "$S" >"$S/evil/bin/zizmor"; chmod +x "$S/evil/bin/zizmor"
run
chk_case symlink-refused "[[ \$rc -eq 2 && ! -e $S/built && ! -e $S/ran ]] && grep -q 'symlink' $S/o"
# world-writable venv dir (0777) -> refused
fresh; mkdir -p "$(cdir)/zizmor-venv-$want"; chmod 700 "$(cdir)"; chmod 0777 "$(cdir)/zizmor-venv-$want"
run
chk_case writable-refused "[[ \$rc -eq 2 && ! -e $S/built ]] && grep -q 'writable' $S/o"
# group-writable (0770) -> refused
chmod 0770 "$(cdir)/zizmor-venv-$want"; run
chk_case groupw-refused "[[ \$rc -eq 2 && ! -e $S/built ]] && grep -q 'writable' $S/o"
# writable parent (0777 cache dir) -> refused
fresh; mkdir -p "$(cdir)"; chmod 0777 "$(cdir)"; run
chk_case parent-writable-refused "[[ \$rc -eq 2 && ! -e $S/built ]] && grep -q 'writable' $S/o"
# symlinked parent -> refused
fresh; mkdir -p "$S/evilp"; chmod 700 "$S/evilp"; mkdir -p "$S/home/.cache"; ln -s "$S/evilp" "$(cdir)"; run
chk_case parent-symlink-refused "[[ \$rc -eq 2 && ! -e $S/built ]] && grep -q 'symlink' $S/o"
# override: same checks; a clean override is used
fresh; mkdir -p "$S/ov"; chmod 0777 "$S/ov"; run ZIZMOR_VENV="$S/ov/v"
chk_case override-writable-parent-refused "[[ \$rc -eq 2 && ! -e $S/built ]]"
fresh; mkdir -p "$S/ov2/v"; chmod 700 "$S/ov2" "$S/ov2/v"; ln -s "$S/ov2/v" "$S/ov2/l"; run ZIZMOR_VENV="$S/ov2/l"
chk_case override-symlink-refused "[[ \$rc -eq 2 && ! -e $S/built ]]"
rm -rf "$S/ov3"; mkdir -p "$S/ov3"; chmod 700 "$S/ov3"; fresh; run ZIZMOR_VENV="$S/ov3/v"
chk_case override-used "[[ -x $S/ov3/v/bin/zizmor && -f $S/ran ]]"

# W3: a relative XDG_CACHE_HOME / ZIZMOR_VENV is refused (the script cd's to the repo root, so it would resolve elsewhere)
fresh; mkdir -p "$S/rel"; run XDG_CACHE_HOME="rel"
chk_case relxdg-refused "[[ \$rc -eq 2 && ! -e $S/built ]] && grep -q 'absolute' $S/o"
fresh; run ZIZMOR_VENV="rel/v"
chk_case relvenv-refused "[[ \$rc -eq 2 && ! -e $S/built ]] && grep -q 'absolute' $S/o"
# W4: venv created under umask 077 even if the caller has umask 000, and left 0700
fresh; UM=000 run
chk_case umask-077 "[[ -f $S/built && \$(sort -u $S/umask) == 0077 ]]"
chk_case venv-mode-700 "[[ \$(stat -c %a $(cdir)/zizmor-venv-$want 2>/dev/null || stat -f %Lp $(cdir)/zizmor-venv-$want) == 700 ]]"
# W5: HOME unset (no XDG, no override) -> exit 2, not 1
fresh; rm -f "$S/built" "$S/o"
env -i PATH="$S/stub:/usr/bin:/bin" TMPDIR="$S" bash "$chk" "$S/wf" >"$S/o" 2>&1; rc=$?
chk_case nohome-rc2 "[[ \$rc -eq 2 && ! -e $S/built ]] && grep -q 'HOME unset' $S/o"
# W2: the base dir (XDG_CACHE_HOME, or ~/.cache) is refused when it is a symlink
fresh; mkdir -p "$S/evilb"; chmod 700 "$S/evilb"; ln -s "$S/evilb" "$S/home/.cache"; run
chk_case base-symlink-refused "[[ \$rc -eq 2 && ! -e $S/built && ! -e $S/evilb/production-skills ]] && grep -q 'symlink' $S/o"
fresh; mkdir -p "$S/evilx"; rm -rf "$S/xdgl"; ln -s "$S/evilx" "$S/xdgl"; run XDG_CACHE_HOME="$S/xdgl"
chk_case xdg-base-symlink-refused "[[ \$rc -eq 2 && ! -e $S/built && ! -e $S/evilx/production-skills ]] && grep -q 'symlink' $S/o"

# DELETION GUARD: $venv is deleted only when empty, or holds pyvenv.cfg AND this script's marker; else exit 2, nothing deleted
fresh; mkdir -p "$S/ov4/v/sub"; chmod 700 "$S/ov4" "$S/ov4/v"; echo precious >"$S/ov4/v/user.txt"; echo x >"$S/ov4/v/sub/f"; run ZIZMOR_VENV="$S/ov4/v"
chk_case nonvenv-refused "[[ \$rc -eq 2 && ! -e $S/built && -f $S/ov4/v/user.txt && -f $S/ov4/v/sub/f ]] && grep -q 'refusing to delete $S/ov4/v: not a venv this script created' $S/o"
rm -rf "$S/ov4"; fresh; mkdir -p "$S/ov5/v"; chmod 700 "$S/ov5" "$S/ov5/v"; echo "home = x" >"$S/ov5/v/pyvenv.cfg"; echo keep >"$S/ov5/v/keep"; run ZIZMOR_VENV="$S/ov5/v"
chk_case cfg-nomarker-refused "[[ \$rc -eq 2 && ! -e $S/built && -f $S/ov5/v/keep && -f $S/ov5/v/pyvenv.cfg ]] && grep -q 'not a venv this script created' $S/o && grep -q 'by hand' $S/o"
rm -rf "$S/ov5"; fresh; mkdir -p "$S/ov6/v"; chmod 700 "$S/ov6" "$S/ov6/v"; run ZIZMOR_VENV="$S/ov6/v"
chk_case empty-rebuilt "[[ -f $S/built && -f $S/ov6/v/.production-skills-zizmor-venv && -f $S/ran ]]"
chk_case marker-written "[[ \$(cat $S/ov6/v/.production-skills-zizmor-venv) == $want ]]"
rm -rf "$S/ov6"; fresh; mkdir -p "$S/ov7/v/bin"; chmod 700 "$S/ov7" "$S/ov7/v"; echo "home = x" >"$S/ov7/v/pyvenv.cfg"; echo old >"$S/ov7/v/.production-skills-zizmor-venv"
printf '#!/bin/sh\necho "zizmor 0.0.1"\n' >"$S/ov7/v/bin/zizmor"; chmod +x "$S/ov7/v/bin/zizmor"; echo stale >"$S/ov7/v/stale"; run ZIZMOR_VENV="$S/ov7/v"
chk_case marker-wrongver-rebuilt "[[ -f $S/built && ! -e $S/ov7/v/stale && -f $S/ran ]]"
rm -rf "$S/ov7"; fresh; mkdir -p "$S/ov8/v"; chmod 700 "$S/ov8" "$S/ov8/v"; echo 0 >"$S/ov8/v/.production-skills-zizmor-venv"; echo keep >"$S/ov8/v/keep"; run ZIZMOR_VENV="$S/ov8/v"
chk_case marker-nocfg-refused "[[ \$rc -eq 2 && ! -e $S/built && -f $S/ov8/v/keep ]] && grep -q 'not a venv this script created' $S/o"
rm -rf "$S/ov8"; fresh; echo precious >"$S/home/user.txt"; chmod 700 "$S/home"; run ZIZMOR_VENV="$S/home"
chk_case home-refused "[[ \$rc -eq 2 && ! -e $S/built && -f $S/home/user.txt ]] && grep -q 'refusing to delete' $S/o"
fresh; chmod 700 "$S/home"; run ZIZMOR_VENV="$S/home"
chk_case home-empty-refused "[[ \$rc -eq 2 && ! -e $S/built && -d $S/home ]] && grep -q 'refusing to delete' $S/o"

# CANONICAL REFUSAL (validator b209b5cb): $HOME/, $HOME//, $HOME/./ and an ANCESTOR of HOME are HOME, however spelled; each is refused
# even with a FORGED marker (pyvenv.cfg + marker planted), and nothing is deleted. A symlinked pyvenv.cfg is not proof of our venv either.
forge() { # dir: plant a forged venv marker plus user data
  mkdir -p "$1"; chmod 700 "$1"; echo "home = x" >"$1/pyvenv.cfg"; echo x >"$1/.production-skills-zizmor-venv"; echo precious >"$1/user.txt"
}
for sp in "/" "//" "/./" "/../home/"; do
  case "$sp" in "/") nm=slash ;; "//") nm=dslash ;; "/./") nm=dotslash ;; *) nm=dotdot ;; esac
  fresh; forge "$S/home"; run ZIZMOR_VENV="$S/home$sp"
  chk_case "home-$nm-forged-refused" "[[ \$rc -eq 2 && ! -e $S/built && -f $S/home/user.txt && -f $S/home/pyvenv.cfg && -f $S/home/.production-skills-zizmor-venv ]] && grep -q 'refusing' $S/o"
done
rm -rf "$S/anc"; fresh; forge "$S/anc/mid"; mkdir -p "$S/anc/mid/home"; chmod 700 "$S/anc/mid/home"
run HOME="$S/anc/mid/home" ZIZMOR_VENV="$S/anc/mid"
chk_case ancestor-of-home-forged-refused "[[ \$rc -eq 2 && ! -e $S/built && -f $S/anc/mid/user.txt && -d $S/anc/mid/home ]] && grep -q 'refusing' $S/o"
run HOME="$S/anc/mid/home" ZIZMOR_VENV="$S/anc/mid//"
chk_case ancestor-dslash-forged-refused "[[ \$rc -eq 2 && ! -e $S/built && -f $S/anc/mid/user.txt && -d $S/anc/mid/home ]]"
rm -rf "$S/anc"
rm -rf "$S/ov9"; fresh; mkdir -p "$S/ov9/v"; chmod 700 "$S/ov9" "$S/ov9/v"; echo "home = x" >"$S/ov9/real.cfg"; ln -s "$S/ov9/real.cfg" "$S/ov9/v/pyvenv.cfg"
echo x >"$S/ov9/v/.production-skills-zizmor-venv"; echo precious >"$S/ov9/v/user.txt"; run ZIZMOR_VENV="$S/ov9/v"
chk_case cfg-symlink-refused "[[ \$rc -eq 2 && ! -e $S/built && -f $S/ov9/v/user.txt && -L $S/ov9/v/pyvenv.cfg ]] && grep -q 'not a venv this script created' $S/o"
rm -rf "$S/ov9"

# mutation proof: one mutation per check -> the matching case must go RED
if [[ -z "${ZV_CHECK:-}" ]]; then
  mut() { # name sed-expr expected-failing-pattern
    rm -rf "$S/m"; mkdir -p "$S/m/scripts" "$S/m/ci" "$S/m/benchmarks"; cp "$root/ci/zizmor-requirements.txt" "$S/m/ci/"
    sed "$2" "$chk" >"$S/m/scripts/zizmor-check.sh"; cmp -s "$chk" "$S/m/scripts/zizmor-check.sh" && { fail=$((fail+1)); echo "FAIL mutation $1 did not apply"; return; }
    ZV_CHECK="$S/m/scripts/zizmor-check.sh" bash "$here/$(basename "$0")" >"$S/mo" 2>&1
    if grep -q "FAIL $3" "$S/mo"; then ok=$((ok+1)); else fail=$((fail+1)); echo "FAIL mutation $1 stayed green"; fi
  }
  mut symlink 's/if \[\[ -L "\$d" \]\]; then/if false; then/' symlink-refused
  mut writable 's/if (( (8#\${st##\* }) \& 8#022 )); then/if false; then/' writable-refused
  mut owner 's/!= "\$(id -u)" \]\]; then/!= "x" ]]; then/' normal-built
  mut relxdg 's#\[\[ "\$base" == /\* \]\] ||#true ||#' relxdg-refused
  mut relvenv 's#\[\[ "\$venv" == /\* \]\] ||#true ||#' relvenv-refused
  mut umask 's#( umask 077 \&\& python3#( python3#' umask-077
  mut chmod 's# \&\& chmod 700 "\$venv"##' venv-mode-700
  mut nohome 's#\[\[ -n "\${HOME:-}" \]\] ||#true ||#' nohome-rc2
  mut basesym 's#if \[\[ -L "\$base" \]\]; then#if false; then#' base-symlink-refused
  mut default 's#venv="\$base/production-skills/#venv="${TMPDIR:-/tmp}/#' normal-built
  mut nonvenv 's#^      elif \[\[ -f "\$venv/pyvenv.cfg" \&\& ! -L "\$venv/pyvenv.cfg" \&\& -f "\$marker" \&\& ! -L "\$marker" \]\]; then#      elif true; then#' nonvenv-refused
  mut nomarker 's# \&\& -f "\$marker" \&\& ! -L "\$marker" \]\]; then# ]]; then#' cfg-nomarker-refused
  mut nocfg 's#\[\[ -f "\$venv/pyvenv.cfg" \&\& ! -L "\$venv/pyvenv.cfg" \&\& -f "\$marker"#[[ -f "$marker"#' marker-nocfg-refused
  mut emptyguard 's#elif \[\[ -z "\$(find "\$venv" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" \]\]; then#elif true; then#' nonvenv-refused
  mut emptyrebuild 's#rmdir "\$venv" ||#false ||#' empty-rebuilt
  mut nowritemarker 's# \&\& printf .%s\\n. "\$want" >"\$venv/.production-skills-zizmor-venv"##' marker-written
  mut homeguard 's#"\$venv" == "\${chome:-/nonexistent}"#"\$venv" == "/nonexistent"#; s#"\$venv" == "\$chome" || ##' home-empty-refused
  mut canon 's#^  venv=\$(canon "\$venv") ||.*#  venv="$vraw"#' home-dotslash-forged-refused
  mut ancestor 's#"\$chome" == "\$venv"/\*#"$chome" == "/nonexistent"#' ancestor-of-home-forged-refused
  mut cfglink 's# \&\& ! -L "\$venv/pyvenv.cfg"##' cfg-symlink-refused
fi
echo "zizmor-venv-safety-selftest: $ok ok, $fail fail"
[[ $fail -eq 0 ]]
