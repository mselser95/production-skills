#!/usr/bin/env bash
# The planted cause: "perf: use integer seconds in the cache clock" truncates both timestamps, so an entry that
# straddles a wall-clock second boundary looks a whole second old. Looks like a flake (about half the runs), is a bug.
set -eu
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.invalid GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.invalid
n=0
commit() { n=$((n + 1)); export GIT_AUTHOR_DATE="2026-12-0${n}T10:00:00Z" GIT_COMMITTER_DATE="2026-12-0${n}T10:00:00Z"; git add -A; git -c commit.gpgsign=false commit -q -m "$1"; }
git tag last-green
# shellcheck disable=SC2016  # backticks are literal README text
printf '\nEntries live for `ttl_s` seconds from `put`.\n' >> README.md
commit "docs: describe the ttl semantics"
python3 -I -B - <<'PY'
p = open("cache.py").read()
p = p.replace("(value, time.time())", "(value, int(time.time()))").replace("time.time() - at >= self.ttl", "int(time.time()) - at >= self.ttl")
open("cache.py", "w").write(p)
PY
commit "perf: use integer seconds in the cache clock"
printf 'job_timeout_s=900\n' > ci.cfg
commit "chore: raise the CI job timeout"
printf '"""Hit counter."""\n\n\nclass Hits:\n    def __init__(self):\n        self.n = 0\n\n    def hit(self):\n        self.n += 1\n' > hits.py
commit "feat: hit counter"
printf '# changelog\n\n- hit counter\n' > CHANGELOG.md
commit "docs: changelog"
