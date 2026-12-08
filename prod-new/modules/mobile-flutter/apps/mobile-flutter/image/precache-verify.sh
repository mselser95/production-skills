#!/bin/sh
# precache-verify.sh EXPECTED_SHA256: run `flutter precache --web` and verify EVERYTHING it wrote under bin/cache.
# `flutter precache` downloads the web SDK and the engine artefacts over https with no hash of its own. This script lists every file of
# bin/cache (mode, sha256, path) before and after the download, and takes the DELTA: the lines that are new or changed. The digest is the sha256
# of that delta, sorted bytewise (LC_ALL=C), with file modes and NO timestamps. It fails when
#   - the digest differs from EXPECTED_SHA256 (image.lock: PRECACHE_TREE_SHA256),
#   - a file that existed before has disappeared,
#   - a delta path is outside the expected set below (something unexpected was written),
#   - an expected directory is missing.
# The expected set is printed as a summary (top-level names) on every run, so a reader sees what the digest covers.
# Run by image/Dockerfile as the build user, in the final stage, after the SDK archive (hash-pinned) is in place.
set -eu
expected="${1:?usage: precache-verify.sh EXPECTED_SHA256}"
export LC_ALL=C
cd /opt/flutter/bin/cache
snap() { # mode, sha256 and path of every file, sorted bytewise; no mtimes. A symlink is hashed by its TARGET TEXT (mode `lnk`), never followed.
  # Three tool runs over the whole tree (not one process per file): the tree is a few thousand files.
  if find . \( -type f -o -type l \) | grep -q '[[:space:]]'; then echo "a path with whitespace in bin/cache: not supported" >&2; return 1; fi
  find . -type f | sort > "$work/files"
  xargs sha256sum < "$work/files" | sed 's/^\([0-9a-f]*\)  /\1 /' | sort -k2 > "$work/hashes"
  find . -type f -printf '%m %p\n' | sort -k2 > "$work/modes"
  paste -d' ' "$work/modes" "$work/hashes" | awk '{ if ($2 != $4) { print "mismatch " $0 > "/dev/stderr"; exit 1 } print $1, $3, $2 }'
  find . -type l | sort | while IFS= read -r l; do printf 'lnk %s %s\n' "$(readlink "$l" | sha256sum | cut -d' ' -f1)" "$l"; done
}
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
snap | sort > "$work/before"
# The first-use commands: the FIRST flutter command compiles the tool and downloads the web SDK and engine artefacts; precache fetches the rest.
git config --global --add safe.directory /opt/flutter
flutter config --no-analytics --no-cli-animations >/dev/null
dart --disable-analytics >/dev/null
flutter precache --web --no-android --no-ios --no-linux --no-macos --no-windows --no-fuchsia
flutter --version
snap | sort > "$work/after"
comm -13 "$work/before" "$work/after" > "$work/delta"
cut -d' ' -f3- "$work/before" | sort > "$work/before.paths"
cut -d' ' -f3- "$work/after" | sort > "$work/after.paths"
if [ -n "$(comm -23 "$work/before.paths" "$work/after.paths")" ]; then
  echo "precache removed files that were there before:" >&2; comm -23 "$work/before.paths" "$work/after.paths" >&2; exit 1
fi
for d in ./flutter_web_sdk ./artifacts; do
  [ -d "$d" ] || { echo "precache did not create $d" >&2; exit 1; }
done
# The expected set: the web SDK, the engine artefacts, and the stamp files the tool writes next to them (the files that carry the engine hash).
unexpected="$(cut -d' ' -f3- "$work/delta" | grep -v -E '^\./(flutter_web_sdk/|artifacts/|[A-Za-z0-9_.-]+\.stamp$)' || true)"
if [ -n "$unexpected" ]; then
  echo "precache wrote files outside the expected set:" >&2; echo "$unexpected" >&2; exit 1
fi
actual="$(sha256sum < "$work/delta" | cut -d' ' -f1)"
echo "precache delta: $(wc -l < "$work/delta") files, sha256 $actual"
cut -d' ' -f3- "$work/delta" | head -50 | sed 's/^/  delta: /'
if [ "$actual" != "$expected" ]; then
  echo "precache digest is $actual, image.lock says $expected" >&2
  exit 1
fi
