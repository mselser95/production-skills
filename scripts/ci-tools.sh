#!/usr/bin/env bash
# ci-tools.sh -- installs the CI tool pins of ci/tools.lock into one directory.
#
#   ci-tools.sh key                       print sha256(ci/tools.lock): the actions/cache key
#   ci-tools.sh install DIR               download-or-reuse, VERIFY, then extract into DIR
#   ci-tools.sh check DIR                 verify the archives under DIR/dl against the lock only
#   (either command takes --lock FILE before DIR/after the verb to read another lock)
#
# What is cached is DIR/dl: the downloaded artifacts. Every `install` re-hashes each cached
# artifact against the sha256 in the lock BEFORE use. A mismatch (a poisoned or truncated cache
# entry) is REFUSED: the entry is deleted, fetched again, and checked again; a fresh download that
# still mismatches is exit 1 and nothing from it is installed. bin/ and py/ are rebuilt from the
# verified artifacts on every install, so a tampered extracted tree in a cache is overwritten too.
# After install: DIR/bin holds the binaries (add to PATH); PyYAML is installed from its VERIFIED wheel
# into the interpreter itself (pip --no-index --no-deps: never a resolver, never the network), because
# gates run `python3 -I`, which ignores PYTHONPATH. bin/ is built in a stage dir and moved into place
# only when EVERY row succeeded, and the wheel is installed last: a failed install leaves no half-filled
# bin/ and no interpreter change. A CPU arch the lock has no `arch` row for is exit 2.
# CAVEAT: if pip succeeded but the installed-version check then fails, bin/ is rolled back but
# site-packages is NOT (pip's change is not undone): the message says "interpreter modified; recreate
# it". On a throwaway runner interpreter that is the right answer; never run this on a shared one.
# Exit 0 ok, 1 refused/failed, 2 usage or unsupported arch.
set -uo pipefail

case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
root=$(cd "$here/.." && pwd)
lock=$root/ci/tools.lock

die() { echo "ci-tools: $*" >&2; exit 1; }
usage() { echo "usage: ci-tools.sh [--lock FILE] key | install DIR | check DIR" >&2; exit 2; }

sha_of() { # file -> hex
  if command -v sha256sum >/dev/null 2>&1; then sha256sum -- "$1" | cut -d' ' -f1
  else shasum -a 256 -- "$1" | cut -d' ' -f1; fi
}

if [ "${1:-}" = "--lock" ]; then [ $# -ge 2 ] || usage; lock=$2; shift 2; fi
[ $# -ge 1 ] || usage
verb=$1; shift
if [ "${1:-}" = "--lock" ]; then [ $# -ge 2 ] || usage; lock=$2; shift 2; fi
[ -r "$lock" ] || die "no lock at $lock"

if [ "$verb" = key ]; then
  [ $# -eq 0 ] || usage
  sha_of "$lock" # MUT:key_without_lock
  exit 0
fi
case $verb in install | check) ;; *) usage ;; esac
[ $# -eq 1 ] && [ -n "$1" ] || usage
dir=$1
case $dir in -*) die "DIR must not start with '-'" ;; esac

re_name='^[A-Za-z0-9._-]+$'
re_sha='^[0-9a-f]{64}$'
re_url='^https://[A-Za-z0-9._/~+-]+$'
re_member='^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$'
dotdot() { case /$1/ in */../* | */./*) return 0 ;; esac; return 1; } # a path with a . or .. segment

arch=$(uname -m)
if ! awk -v a="$arch" '$1 == "arch" && $2 == a { f = 1 } END { exit !f }' "$lock"; then # MUT:no_arch_check
  echo "ci-tools: unsupported CPU arch '$arch': the lock has no 'arch $arch' row; refusing to install foreign binaries" >&2
  exit 2
fi

mkdir -p -- "$dir/dl" || die "cannot create $dir/dl"

# fetch URL SHA FILE: verified artifact at FILE, or exit 1.
fetch_verified() {
  local url=$1 sha=$2 f=$3 got tmp
  if [ -e "$f" ] || [ -L "$f" ]; then
    got=
    if [ -f "$f" ] && [ ! -L "$f" ]; then got=$(sha_of "$f"); fi
    if [ "$got" = "$sha" ]; then return 0; fi # MUT:cache_unverified
    echo "ci-tools: REFUSED cached ${f##*/} (sha256 ${got:-unreadable} != lock $sha)" >&2
    rm -f -- "$f"
  fi
  [ "$verb" = install ] || die "missing ${f##*/}"
  tmp=$f.part
  rm -f -- "$tmp"
  curl --proto '=https' --tlsv1.2 -fsSL --retry 3 -o "$tmp" -- "$url" || die "download failed: $url"
  got=$(sha_of "$tmp")
  if [ "$got" != "$sha" ]; then # MUT:no_verify_download
    rm -f -- "$tmp"
    die "REFUSED download ${url##*/}: sha256 $got != lock $sha"
  fi
  mv -- "$tmp" "$f"
}

pytag=$(python3 -I -c 'import sys; print("cp%d%d" % sys.version_info[:2])' 2>/dev/null) || pytag=
n=0
wheel_seen=0
wheel_done=0
work=$(mktemp -d) || die "mktemp failed"
stage=$(mktemp -d "$dir/.stage.XXXXXX") || die "mktemp failed"
trap 'rm -rf -- "$work" "$stage"' EXIT
bin_stage=$stage/bin # MUT:non_atomic
mkdir -p -- "$bin_stage"
wheel_file=; wheel_name=; wheel_sha=

while read -r kind a b c d e extra; do
  case $kind in '' | '#'*) continue ;; esac
  [ -z "${extra:-}" ] || die "lock: extra field on a $kind row"
  case $kind in
    archive) # NAME URL SHA MEMBER BIN
      [[ $a =~ $re_name && $b =~ $re_url && $c =~ $re_sha && $d =~ $re_member && $e =~ $re_name ]] \
        || die "lock: malformed archive row for ${a:-?}"
      ! dotdot "$d" || die "lock: archive member with a . or .. segment: $d"
      f=$dir/dl/${b##*/}
      fetch_verified "$b" "$c" "$f"
      if [ "$verb" = install ]; then
        rm -rf -- "${work:?}/x"; mkdir -p -- "$work/x"
        tar -xf "$f" -C "$work/x" -- "$d" || die "cannot extract $d from ${f##*/}"
        [ -f "$work/x/$d" ] && [ ! -L "$work/x/$d" ] || die "$d in ${f##*/} is not a regular file"
        cp -- "$work/x/$d" "$bin_stage/$e" && chmod 755 "$bin_stage/$e" || die "cannot install $e"
      fi
      n=$((n + 1)) ;;
    wheel) # NAME PYTAG URL SHA
      [[ $a =~ $re_name && $b =~ ^cp[0-9]+$ && $c =~ $re_url && $d =~ $re_sha ]] \
        || die "lock: malformed wheel row for ${a:-?}"
      wheel_seen=1
      [ "$b" = "$pytag" ] || continue
      f=$dir/dl/${c##*/}
      fetch_verified "$c" "$d" "$f"
      if [ "$verb" = install ]; then
        wheel_file=$f; wheel_name=$a; wheel_sha=$d
      fi
      wheel_done=$((wheel_done + 1))
      n=$((n + 1)) ;;
    pipreq) # NAME RELPATH SHA
      [[ $a =~ $re_name && $b =~ $re_member && $c =~ $re_sha ]] || die "lock: malformed pipreq row for ${a:-?}"
      ! dotdot "$b" || die "lock: pipreq path with a . or .. segment: $b"
      req=$root/$b
      [ -f "$req" ] && [ ! -L "$req" ] || die "no requirements file $b"
      [ "$(sha_of "$req")" = "$c" ] || die "REFUSED $b: sha256 differs from the lock"
      if [ "$verb" = install ]; then
        # pip enforces the wheel hashes inside the (lock-pinned) requirements file, on a cached
        # wheel as on a fresh one; a cached wheel it refuses is deleted and fetched once more.
        pipi() { python3 -m pip install --quiet --no-index --find-links "$dir/dl" --require-hashes \
          --only-binary=:all: --no-deps --target "$stage/uvpkg" -r "$req"; }
        if ! pipi 2>"$work/pip.err"; then
          if compgen -G "$dir/dl/$a-*.whl" >/dev/null; then
            echo "ci-tools: REFUSED cached $a wheel (pip: $(tail -n 1 "$work/pip.err"))" >&2
          fi
          rm -f -- "$dir"/dl/"$a"-*.whl
          python3 -m pip download --quiet --require-hashes --only-binary=:all: --no-deps -d "$dir/dl" -r "$req" \
            || die "pip download failed for $a"
          pipi || die "REFUSED $a: pip rejected the fresh download"
        fi
        [ -f "$stage/uvpkg/bin/$a" ] && [ ! -L "$stage/uvpkg/bin/$a" ] || die "no bin/$a in the $a wheel"
        cp -- "$stage/uvpkg/bin/$a" "$bin_stage/$a" && chmod 755 "$bin_stage/$a" || die "cannot install $a"
      fi
      n=$((n + 1)) ;;
    arch) [[ $a =~ ^[A-Za-z0-9_]+$ ]] || die "lock: malformed arch row" ;;
    *) die "lock: unknown row kind '$kind'" ;;
  esac
done <"$lock"

[ "$wheel_seen" -eq 0 ] || [ "$wheel_done" -ge 1 ] || die "no wheel row matches python tag '${pytag:-none}'"
[ "$n" -ge 1 ] || die "lock has no rows"
if [ "$verb" = install ]; then
  if [ -n "$wheel_file" ]; then
    # The interpreter must be one this user may write: pip must never fall back to a user install
    # (`python3 -I` ignores the user site, so it would be invisible and CI would go red).
    interp=$(python3 -I -c 'import sys; print(sys.executable)') || die "cannot ask python3 for its path"
    for lib in purelib platlib; do # MUT:no_platlib_check
      p=$(python3 -I -c 'import sysconfig, sys; print(sysconfig.get_path(sys.argv[1]))' "$lib") || die "cannot ask python3 for $lib"
      if [ ! -d "$p" ] || [ ! -w "$p" ]; then # MUT:no_writable_check
        echo "ci-tools: interpreter $interp is not writable by $(id -u): use a runner-owned interpreter (setup-python)" >&2
        exit 2
      fi
    done
    # TOCTOU: hash a private COPY and install the copy, never the cached path.
    wf=${wheel_file##*/}
    cp -- "$wheel_file" "$stage/$wf" || die "cannot copy $wf"
    [ "$(sha_of "$stage/$wf")" = "$wheel_sha" ] || die "REFUSED $wf: the copy differs from the lock"
  fi
  # bin/ goes into place BEFORE the interpreter changes; a later failure rolls it back.
  if [ -e "$dir/bin" ]; then mv -- "$dir/bin" "$stage/oldbin" || die "cannot set the old bin aside"; fi
  mv -- "$bin_stage" "$dir/bin" || die "cannot move bin into place"
  rollback() {
    rm -rf -- "${dir:?}/bin" # MUT:no_rollback
    if [ -e "$stage/oldbin" ]; then mv -- "$stage/oldbin" "$dir/bin"; fi
    die "$1 (bin/ rolled back)"
  }
  if [ -n "$wheel_file" ]; then
    PIP_USER=0 python3 -m pip install --quiet --disable-pip-version-check --no-index --no-deps --force-reinstall \
      --only-binary=:all: -- "$stage/$wf" || rollback "pip refused the verified wheel $wf" # MUT:install_cached_path
    wv=${wf#"$wheel_name"-}; wv=${wv%%-*}
    got=$(python3 -I -c 'import importlib.metadata as m, sys; print(m.version(sys.argv[1]))' "$wheel_name") \
      || rollback "$wheel_name is not importable by python3 -I after install; interpreter modified; recreate it"
    [ "$got" = "$wv" ] || rollback "installed $wheel_name is $got, the lock's wheel is $wv; interpreter modified; recreate it" # MUT:no_version_check
  fi
fi
echo "ci-tools: ok $verb $n artifacts"
