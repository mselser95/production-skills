#!/usr/bin/env bash
# tool-install-integrity-fitness-selftest.sh -- prove scripts/tool-install-integrity-fitness.sh
# can FAIL: drives the real script against crafted workflows and scripts, both directions, and
# against the repo's own workflows with one checksum line deleted.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
gate="$here/tool-install-integrity-fitness.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sum=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
fails=0
# want <name> <0|1> <rule-or-> : then the workflow body on stdin (a run: block of one step)
yaml() { # yaml <name> <expect> <rule|-> <run-body>
  local name=$1 want=$2 rule=$3 body=$4 d="$tmp/$1" rc=0 out
  mkdir -p "$d"
  { printf 'jobs:\n  a:\n    steps:\n      - name: x\n        run: |\n'; printf '%s\n' "$body" | sed 's/^/          /'; } >"$d/w.yaml"
  out=$(bash "$gate" "$d" 2>&1) || rc=$?
  verdict "$name" "$want" "$rule" "$rc" "$out"
}
script() { # script <name> <expect> <rule|-> <body>
  local name=$1 want=$2 rule=$3 body=$4 d="$tmp/$1" rc=0 out
  mkdir -p "$d"; printf '#!/usr/bin/env bash\n%s\n' "$body" >"$d/s.sh"
  out=$(bash "$gate" "$d" 2>&1) || rc=$?
  verdict "$name" "$want" "$rule" "$rc" "$out"
}
verdict() {
  local name=$1 want=$2 rule=$3 rc=$4 out=$5
  if [[ "$rc" -ne "$want" ]] || { [[ "$rule" != - ]] && [[ "$out" != *"FINDING $rule "* ]]; }; then
    printf 'FAIL  %s: want rc=%s rule=%s got rc=%s\n%s\n' "$name" "$want" "$rule" "$rc" "$out" >&2; fails=$((fails+1))
  else printf 'ok    %s\n' "$name"; fi
}
U=https://github.com/o/r/releases/download/v1.0.0/t.tar.gz
# curl | shell
yaml pipe-sh-red        1 curl-pipe-shell 'curl -sSfL https://example.com/i.sh | sh -s -- -b /usr/local/bin'
yaml pipe-bash-red      1 curl-pipe-shell 'curl -fsSL https://example.com/i.sh | bash'
yaml pipe-sudo-bash-red 1 curl-pipe-shell 'wget -qO- https://example.com/i.sh | sudo -E bash -'
yaml pipe-pinned-red    1 curl-pipe-shell 'curl -sSfL https://raw.githubusercontent.com/o/r/0123456789abcdef0123456789abcdef01234567/install.sh | sh'
yaml procsub-red        1 curl-pipe-shell 'bash <(curl -fsSL https://example.com/i.sh)'
yaml shc-red            1 curl-pipe-shell 'sh -c "$(curl -fsSL https://example.com/i.sh)"'
yaml pipe-continued-red 1 curl-pipe-shell $'curl -sSfL https://example.com/i.sh \\\n  | sh'
yaml echo-then-pipe-red  1 curl-pipe-shell 'echo hi; curl -sSfL https://example.com/i.sh | sh'
yaml pipe-grep-ok       0 - 'curl -sSf http://127.0.0.1:8080/healthz | grep -q sh'
yaml echo-advice-ok     0 - 'echo "install it: curl x | sh is what we do not do"'
# pip
yaml pip-red            1 pip-no-hashes 'python3 -m pip install --quiet PyYAML==6.0.2'
yaml pip3-red           1 pip-no-hashes 'pip3 install requests'
yaml uvpip-red          1 pip-no-hashes 'uv pip install ruff'
yaml pipx-red           1 pip-no-hashes 'pipx install black'
yaml pip-run-key-red    1 pip-no-hashes 'sudo pip install x'
yaml pip-hashes-ok      0 - 'python3 -m pip install --quiet --require-hashes --only-binary=:all: -r ci/req.txt'
yaml pip-env-ok         0 - 'PIP_REQUIRE_HASHES=1 pip install -r ci/req.txt'
yaml pip-echo-ok        0 - 'echo "missing: pip install pyyaml" >&2'
# archives
yaml tar-pipe-red       1 archive-no-checksum "curl -fsSL $U | tar -xzf - -C /tmp"
yaml nosum-red          1 archive-no-checksum $'curl -fsSL -o t.tgz '"$U"$'\ntar -xzf t.tgz'
yaml sum-after-use-red  1 archive-no-checksum $'curl -fsSL -o t.tgz '"$U"$'\ntar -xzf t.tgz\necho "'"$sum"'  t.tgz" | sha256sum -c -'
yaml bin-nosum-red      1 archive-no-checksum $'curl -fsSL -o tool https://example.com/tool\nchmod +x tool'
yaml ghrel-nosum-red    1 archive-no-checksum $'gh release download v1 -R o/r -p t.tgz -O t.tgz\ntar -xzf t.tgz'
yaml sum-ok             0 - $'curl -fsSL -o t.tgz '"$U"$'\necho "'"$sum"'  t.tgz" | sha256sum -c -\ntar -xzf t.tgz'
yaml shasum-ok          0 - $'curl -fsSL -o t.tgz '"$U"$'\necho "'"$sum"'  t.tgz" | shasum -a 256 -c -\ntar -xzf t.tgz'
yaml sum-check-flag-ok  0 - $'curl -fsSL -o t.tgz '"$U"$'\necho "'"$sum"'  t.tgz" | sha256sum --check -\ntar -xzf t.tgz'
yaml localhost-ok       0 - 'curl -sf -o /dev/null http://localhost:8080/healthz'
yaml other-step-sum-red 1 archive-no-checksum $'curl -fsSL -o t.tgz '"$U"$'\ntar -xzf t.tgz\n' # window ends at the step
script sh-nosum-red     1 archive-no-checksum "curl -fsSL -o t.tgz $U"
script sh-sum-ok        0 - $'curl -fsSL -o t.tgz '"$U"$'\necho "'"$sum"'  t.tgz" | sha256sum -c -\ntar -xzf t.tgz'
script sh-pipe-red      1 curl-pipe-shell 'curl -sSfL https://example.com/i.sh | sh'
# go install
yaml go-latest-red      1 go-install-unpinned 'go install github.com/rhysd/actionlint/cmd/actionlint@latest'
yaml go-retry-main-red  1 go-install-unpinned 'bash scripts/retry.sh go install example.com/x/cmd/x@main'
yaml go-pinned-ok       0 - 'go install github.com/rhysd/actionlint/cmd/actionlint@v1.7.12'
yaml go-msg-ok          0 - 'echo "install it: go install x/y@latest" >&2'

# a second step must not borrow the first step's checksum
d="$tmp/two-steps"; mkdir -p "$d"
printf 'jobs:\n  a:\n    steps:\n      - name: one\n        run: |\n          echo "%s  a.tgz" | sha256sum -c -\n      - name: two\n        run: |\n          curl -fsSL -o b.tgz %s\n          tar -xzf b.tgz\n' "$sum" "$U" >"$d/w.yaml"
rc=0; out=$(bash "$gate" "$d" 2>&1) || rc=$?; verdict two-steps-red 1 archive-no-checksum "$rc" "$out"

# ... nor may a LATER step's checksum excuse an earlier fetch
d="$tmp/later-step"; mkdir -p "$d"
printf 'jobs:\n  a:\n    steps:\n      - name: one\n        run: |\n          curl -fsSL -o b.tgz %s\n      - name: two\n        run: |\n          echo "%s  a.tgz" | sha256sum -c -\n' "$U" "$sum" >"$d/w.yaml"
rc=0; out=$(bash "$gate" "$d" 2>&1) || rc=$?; verdict later-step-red 1 archive-no-checksum "$rc" "$out"

# allowlist: an excuse needs a rule and a reason
d="$tmp/allow"; mkdir -p "$d"; printf 'curl -sSfL https://example.com/i.sh | sh\n' >"$d/s.sh"
printf '*/s.sh\tcurl-pipe-shell\tvendor installer, reviewed 2026-12-13, no archive exists\n' >"$d/ok.tsv"
rc=0; out=$(bash "$gate" --allowlist "$d/ok.tsv" "$d/s.sh" 2>&1) || rc=$?; verdict allow-ok 0 - "$rc" "$out"
printf '*/s.sh\tpip-no-hashes\tother rule\n' >"$d/wrongrule.tsv"
rc=0; out=$(bash "$gate" --allowlist "$d/wrongrule.tsv" "$d/s.sh" 2>&1) || rc=$?; verdict allow-wrong-rule-red 1 curl-pipe-shell "$rc" "$out"
printf '*/s.sh\tcurl-pipe-shell\t\n' >"$d/noreason.tsv"
rc=0; out=$(bash "$gate" --allowlist "$d/noreason.tsv" "$d/s.sh" 2>&1) || rc=$?; verdict allow-no-reason-red 1 - "$rc" "$out"
printf '*/s.sh\tnot-a-rule\twhy\n' >"$d/badrule.tsv"
rc=0; out=$(bash "$gate" --allowlist "$d/badrule.tsv" "$d/s.sh" 2>&1) || rc=$?; verdict allow-bad-rule-red 1 - "$rc" "$out"

# a scan of nothing is not clean
mkdir -p "$tmp/empty"; rc=0; out=$(bash "$gate" "$tmp/empty" 2>&1) || rc=$?; verdict zero-files-red 1 - "$rc" "$out"

# the repo's own workflows and scripts: clean as shipped; red when ONE checksum line is dropped
if [[ -d "$here/../.github/workflows" ]]; then
  real="$here/../.github/workflows"
  rc=0; out=$(bash "$gate" "$real" 2>&1) || rc=$?; verdict real-workflows-ok 0 - "$rc" "$out"
  if grep -qE 'sha256sum -c' "$real"/*.y*ml 2>/dev/null; then
    m="$tmp/mut"; mkdir -p "$m"; cp "$real"/*.y*ml "$m"/
    sed -i.bak '/sha256sum -c/d' "$m"/*.y*ml; rm -f "$m"/*.bak
    rc=0; out=$(bash "$gate" "$m" 2>&1) || rc=$?; verdict real-sum-dropped-red 1 archive-no-checksum "$rc" "$out"
  fi
fi

[[ "$fails" -eq 0 ]] || { printf 'tool-install-integrity-fitness-selftest: %d FAIL\n' "$fails" >&2; exit 1; }
echo "tool-install-integrity-fitness-selftest: all cases behaved"
