#!/usr/bin/env bash
# repo-policy-check.sh [ROOT] -- the repo's own security hygiene: SECURITY.md exists and is non-empty, and
# .github/dependabot.yml exists, parses, and has an update entry for github-actions. Exit 0 clean, 1 a finding.
set -uo pipefail
root="${1:-.}"
rc=0
[[ -s "$root/SECURITY.md" ]] || { echo "repo-policy: SECURITY.md missing or empty" >&2; rc=1; }
dep="$root/.github/dependabot.yml"
if [[ ! -s "$dep" ]]; then
  echo "repo-policy: .github/dependabot.yml missing or empty" >&2
  rc=1
else
  python3 -I - "$dep" <<'PY' || rc=1
import sys
try:
    import yaml
except ImportError:
    print("repo-policy: PyYAML missing", file=sys.stderr); sys.exit(2)
try:
    d = yaml.safe_load(open(sys.argv[1]))
except yaml.YAMLError as e:
    print("repo-policy: dependabot.yml does not parse: %s" % e, file=sys.stderr); sys.exit(1)
ups = d.get("updates") if isinstance(d, dict) else None
if d.get("version") != 2 or not isinstance(ups, list):
    print("repo-policy: dependabot.yml needs version: 2 and an updates list", file=sys.stderr); sys.exit(1)
if not any(isinstance(u, dict) and u.get("package-ecosystem") == "github-actions" for u in ups):
    print("repo-policy: dependabot.yml has no github-actions update", file=sys.stderr); sys.exit(1)
PY
fi
(( rc == 0 )) && echo "repo-policy: SECURITY.md and dependabot.yml ok"
exit "$rc"
