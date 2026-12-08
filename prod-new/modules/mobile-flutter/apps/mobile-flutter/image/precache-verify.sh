#!/bin/sh
# precache-verify.sh EXPECTED_SHA256: run the Flutter tool's first-use commands (config, analytics off, precache --web, --version) and verify
# EVERYTHING they write, wherever they write it.
# Two independent nets:
#   1. A snapshot (mode, sha256, path; a symlink as `lnk` + the sha256 of its target TEXT; no timestamps) of the whole of /opt/flutter AND the build
#      user's HOME, before and after. The DELTA (lines new or changed) is hashed, sorted bytewise (LC_ALL=C), and must equal EXPECTED_SHA256
#      (image.lock: PRECACHE_TREE_SHA256).
#   2. `find / -xdev -newer <marker>` over the whole filesystem (minus /proc, /sys, /dev and this script's own scratch under /tmp): every file or
#      symlink that is newer than the marker, made before the first command, must be in the delta. Anything the commands wrote elsewhere shows up here.
# It fails when the digest differs, when a file that existed before has disappeared, when a delta path or a `-newer` path is outside the expected
# set, or when an expected directory is missing. Run by image/Dockerfile as the build user, in the final stage, after the SDK archive (hash-pinned)
# is in place; HOME is the build user's.
set -eu
expected="${1:?usage: precache-verify.sh EXPECTED_SHA256}"
export LC_ALL=C
roots="/opt/flutter $HOME"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
snap() { # mode, sha256 and path of every file under the roots, sorted bytewise; no mtimes. A symlink is hashed by its TARGET TEXT, never followed.
  # A path may hold spaces (a path is the rest of the line); a newline in a path is refused. Three tool runs over the whole tree, not one process per file.
  # shellcheck disable=SC2086
  if [ "$(find $roots \( -type f -o -type l \) -name '*
*' | wc -l)" != 0 ]; then echo "a newline in a path under $roots: not supported" >&2; return 1; fi
  # shellcheck disable=SC2086
  find $roots -type f -print0 | sort -z > "$work/files0"
  # EVERY file is hashed whole: there is no exclusion of any file or line. (An earlier version stripped a `"generated": "<time>"` line from
  # `.dart_tool/package_config.json`; measured on the pinned SDK, none of the three package_config.json files holds that key, so it never removed
  # anything and is gone. If a future SDK writes a timestamp, two from-scratch builds differ and the proof fails: that is the signal, not a filter.)
  xargs -0 -r sha256sum < "$work/files0" | sed 's/^\([0-9a-f]*\)  /\1 /' | sort -k2 > "$work/hashes"
  # shellcheck disable=SC2086
  find $roots -type f -printf '%m %p\n' > "$work/modes"
  awk 'NR == FNR { m[substr($0, index($0, " ") + 1)] = $1; next }
       { h = $1; p = substr($0, index($0, " ") + 1); if (!(p in m)) { print "no mode for " p > "/dev/stderr"; bad = 1; next } print m[p], h, p }
       END { exit bad }' "$work/modes" "$work/hashes"
  # shellcheck disable=SC2086
  find $roots -type l | while IFS= read -r l; do printf 'lnk %s %s\n' "$(readlink "$l" | sha256sum | cut -d' ' -f1)" "$l"; done
}
snap > "$work/before.raw"
sort "$work/before.raw" > "$work/before"
: > "$work/marker"
# The Flutter tool runs `pub get` for ITS OWN dependencies (packages/flutter_tools) on first use. ONLINE that contacts pub.dev for the version listings
# (about 100 `<package>-versions.json` files that differ from run to run), and OFFLINE it retries for tens of minutes and fails (measured: 43 minutes in
# `flutter precache`, then "Failed to update packages"). So the dependencies are installed from the package archives that ship inside the hash-pinned
# Flutter archive (`dart pub cache preload`) and resolved with `--offline`, BEFORE the tool asks: it then finds its package config current and never
# opens a connection. The Dockerfile runs this script with `RUN --network=none`, so a download cannot happen at all.
dart pub cache preload /opt/flutter/.pub-preload-cache/*.tar.gz
dart pub --directory /opt/flutter/packages/flutter_tools get --offline --example
# The first-use commands: the FIRST flutter command compiles the tool; precache (the web SDK and engine artefacts are already in the archive) checks it.
git config --global --add safe.directory /opt/flutter
flutter config --no-analytics --no-cli-animations >/dev/null
dart --disable-analytics >/dev/null
flutter precache --web --no-android --no-ios --no-linux --no-macos --no-windows --no-fuchsia
flutter --version
snap > "$work/after.raw"
sort "$work/after.raw" > "$work/after"
comm -13 "$work/before" "$work/after" > "$work/delta"
cut -d' ' -f3- "$work/before" | sort > "$work/before.paths"
cut -d' ' -f3- "$work/after" | sort > "$work/after.paths"
# A removal counts like a write: each removed file would enter the digest as `rm <mode> <sha256> <path>`, and the expected-removal set is EMPTY, so any
# removal fails the build (online, the tool used to consume the preloaded package archives; offline with `dart pub cache preload` it does not).
comm -23 "$work/before.paths" "$work/after.paths" > "$work/removed.paths"
awk 'NR == FNR { r[$0] = 1; next } { p = substr($0, index(substr($0, index($0, " ") + 1), " ") + index($0, " ") + 1); if (p in r) print "rm", $0 }' "$work/removed.paths" "$work/before" | sort > "$work/removed"
EXPECTED_REMOVED='^$' # nothing may be removed (the preloaded package archives stay where they are)
gone="$(grep -v -E "$EXPECTED_REMOVED" "$work/removed.paths" || true)"
if [ -n "$gone" ]; then
  echo "the first-use commands removed files that were there before:" >&2; echo "$gone" | head -50 >&2; exit 1
fi
for d in /opt/flutter/bin/cache/flutter_web_sdk /opt/flutter/bin/cache/artifacts; do
  [ -d "$d" ] || { echo "did not create $d" >&2; exit 1; }
done
# Net 2: everything newer than the marker, anywhere on this filesystem. Directories change when a file is added to them, so only files and links count.
find / -xdev \( -path /proc -o -path /sys -o -path /dev -o -path "$work" \) -prune -o \( -type f -o -type l \) -newer "$work/marker" -print 2>/dev/null | sort > "$work/newer"
cut -d' ' -f3- "$work/delta" | sort > "$work/delta.paths"
stray="$(comm -13 "$work/delta.paths" "$work/newer")"
# The expected set (absolute paths), named here and nowhere else. MEASURED (see the README): the first flutter command compiles the tool and `pub get`s ITS
# dependencies from pub.dev into the build user's pub cache (about 24 thousand files), writes the tool's package config, and touches stamps; the
# commands above write the user's flutter settings and git config. The digest pins the CONTENT of all of it.
EXPECTED="^($HOME/\\.pub-cache/(hosted|hosted-hashes|active_roots)/|$HOME/\\.config/flutter/settings\$|$HOME/\\.gitconfig\$|/opt/flutter/bin/cache/[A-Za-z0-9_.-]+\\.(stamp|realm)\$|/opt/flutter/bin/cache/lockfile\$|/opt/flutter/packages/flutter_tools/\\.dart_tool/(package_config\\.json|version)\$)"
unexpected="$( { cat "$work/delta.paths"; printf '%s\n' "$stray"; } | grep -v '^$' | sort -u | grep -v -E "$EXPECTED" || true)"
if [ -n "$unexpected" ]; then
  echo "the first-use commands wrote files outside the expected set:" >&2; echo "$unexpected" | head -50 >&2; exit 1
fi
cat "$work/delta" "$work/removed" | sort > "$work/digest-input"
actual="$(sha256sum < "$work/digest-input" | cut -d' ' -f1)"
echo "first-use delta: $(wc -l < "$work/delta") files written and $(wc -l < "$work/removed") removed under $roots, $(wc -l < "$work/newer") files newer than the marker, sha256 $actual"
cut -d' ' -f3- "$work/delta" | sed -E 's#(\.pub-cache/[^/]+/[^/]+)/.*#\1/...#' | sort | uniq -c | sort -rn | head -30 | sed 's/^/  delta: /'
if [ "$actual" != "$expected" ]; then
  echo "first-use digest is $actual, image.lock says $expected" >&2
  exit 1
fi
