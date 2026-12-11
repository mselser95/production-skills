#!/usr/bin/env bash
# infra-ansible static check: hermetic, no docker, seconds. Usage: infra-ansible-check.sh [unit-dir]
# The unit dir defaults to ../infra/ansible beside this script (module layout) or infra/ansible (generated repo).
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
unit=${1:-}
if [[ -z $unit ]]; then
  for c in "$here/../infra/ansible" "$here/../../infra/ansible"; do [[ -d $c ]] && { unit=$c; break; }; done
fi
[[ -d $unit ]] || { echo "FAIL: unit dir not found"; exit 2; }
unit=$(cd "$unit" && pwd)
fails=0
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }

# has <file> <ERE>: some whole line matches. No fork (bash builtin regex); hasi is the case-insensitive variant.
nl=$'\n'
has() { [[ -f $1 ]] || return 1; local c; c=$nl$(<"$1")$nl; [[ $c =~ $nl$2$nl ]]; }
hasi() { local r; shopt -s nocasematch; has "$@"; r=$?; shopt -u nocasematch; return $r; }

# 1. ansible.cfg secure settings
cfg=$unit/ansible.cfg
[[ -f $cfg ]] || fail "ansible.cfg missing"
hasi "$cfg" 'host_key_checking *= *True *' || fail "ansible.cfg: host_key_checking must be True"
hasi "$cfg" 'retry_files_enabled *= *False *' || fail "ansible.cfg: retry_files_enabled must be False"
hasi "$cfg" 'no_target_syslog *= *False *' || fail "ansible.cfg: no_target_syslog must be False"
has "$cfg" '.*StrictHostKeyChecking=(no|accept-new).*' && fail "ansible.cfg: ssh_args weakens StrictHostKeyChecking"

# 2. .ansible-lint: production profile, strict, offline, nothing skipped
lint=$unit/.ansible-lint
[[ -f $lint ]] || fail ".ansible-lint missing"
has "$lint" 'profile: *production *' || fail ".ansible-lint: profile must be production"
has "$lint" 'strict: *true *' || fail ".ansible-lint: strict must be true"
has "$lint" 'offline: *true *' || fail ".ansible-lint: offline must be true"
has "$lint" 'skip_list: *\[\] *' || fail ".ansible-lint: skip_list must be the empty list"
has "$lint" 'warn_list: *\[\] *' || fail ".ansible-lint: warn_list must be the empty list"

# 3. .yamllint
yl=$unit/.yamllint
[[ -f $yl ]] || fail ".yamllint missing"
has "$yl" 'extends: *default.*' || fail ".yamllint must extend default"
has "$yl" '.*forbid-implicit-octal: true.*' || fail ".yamllint: octal-values rules missing"

# 4. requirements.yml: exact pins only
req=$unit/requirements.yml
if [[ -f $req ]]; then
  n_names=0; n_vers=0
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ $line =~ ^[[:space:]]+version:(.*)$ ]]; then
      v=${BASH_REMATCH[1]}; v=${v//[ \"\']/}; n_vers=$((n_vers + 1))
      [[ $v =~ ^==[0-9]+\.[0-9]+\.[0-9]+$ || $v =~ ^[0-9a-f]{40}$ ]] || fail "requirements.yml: version '$v' is not an exact pin (==X.Y.Z or a 40-hex commit)"
    elif [[ $line =~ ^[[:space:]]*-[[:space:]]+(name|src): ]]; then n_names=$((n_names + 1)); fi
  done <"$req"
  [[ $n_names -eq $n_vers ]] || fail "requirements.yml: $n_names entries but $n_vers versions (every entry needs a pin)"
else fail "requirements.yml missing"; fi

# 5. tooling pins: uv hash-pinned, pyproject exact, lock present
has "$unit/ci/uv-requirements.txt" 'uv==[0-9.]+ \\' || fail "ci/uv-requirements.txt: uv must be pinned =="
has "$unit/ci/uv-requirements.txt" '.*--hash=sha256:[0-9a-f]{64}.*' || fail "ci/uv-requirements.txt: no sha256 hashes"
[[ -f $unit/uv.lock ]] || fail "uv.lock missing"
for dep in ansible-core ansible-lint yamllint; do
  has "$unit/pyproject.toml" ".*\"$dep==[0-9]+\.[0-9]+(\.[0-9]+)?\".*" || fail "pyproject.toml: $dep must be pinned with =="
done
has "$unit/pyproject.toml" 'exclude-newer *=.*' || fail "pyproject.toml: [tool.uv] exclude-newer (minimum release age) missing"

# 6. image pin: Dockerfile FROM digest == image.lock digest
lock_digest=; from_digest=
if [[ -f $unit/image.lock ]]; then
  while IFS= read -r line; do [[ $line =~ ^python\.digest\ *=\ *(.*)$ ]] && lock_digest=${BASH_REMATCH[1]}; done <"$unit/image.lock"
fi
if [[ -f $unit/Dockerfile ]]; then
  while IFS= read -r line; do
    [[ -z $from_digest && $line =~ ^FROM\ .*@(sha256:[0-9a-f]{64}) ]] && from_digest=${BASH_REMATCH[1]}
  done <"$unit/Dockerfile"
fi
[[ $lock_digest =~ ^sha256:[0-9a-f]{64}$ ]] || fail "image.lock: python.digest missing or malformed"
[[ -n $from_digest ]] || fail "Dockerfile: FROM is not pinned by sha256 digest"
[[ -z $from_digest || $from_digest == "$lock_digest" ]] || fail "Dockerfile FROM digest differs from image.lock"

# 7. every role has an argument spec
for r in "$unit"/roles/*/; do
  [[ -f ${r}meta/argument_specs.yml ]] || fail "role $(basename "$r"): meta/argument_specs.yml missing"
done

# 8. inventories: each env has hosts + group_vars; vault files are encrypted
for e in dev staging prod ci; do
  [[ -f $unit/inventories/$e/hosts.yml ]] || fail "inventories/$e/hosts.yml missing"
  [[ -d $unit/inventories/$e/group_vars ]] || fail "inventories/$e/group_vars missing"
done
# find, not `**`: bash 3.2 has no globstar
while IFS= read -r v; do
  first=; read -r first <"$v" || true
  [[ $first == '$ANSIBLE_VAULT;'* ]] || fail "${v#"$unit"/}: vault file is not encrypted"
done < <(find "$unit"/inventories -type f -name 'vault*.yml' 2>/dev/null | sort)

# 9. no escape hatches, no private keys, playbooks end in .yml
if grep -rEn '#[[:space:]]*(noqa|ansible-lint[[:space:]]+(ignore|skip))' "$unit" --include='*.yml' --include='*.yaml' >/dev/null 2>&1; then
  fail "noqa / ansible-lint ignore comment found (no escape hatches; the skip_list is empty on purpose)"
fi
grep -rEl 'BEGIN [A-Z ]*PRIVATE KEY' "$unit" --include='*.yml' --include='*.j2' --include='*.cfg' >/dev/null 2>&1 && fail "private key material in tree"
compgen -G "$unit/playbooks/*.yaml" >/dev/null && fail "playbooks must use the .yml extension"
[[ -f $unit/playbooks/site.yml ]] || fail "playbooks/site.yml missing"

# 10. no_log on secrets, no literal secrets in variable files
if command -v python3 >/dev/null 2>&1; then
  out=$(python3 -I "$here/infra_ansible_nolog.py" "$unit") || while IFS= read -r l; do fail "$l"; done <<<"$out"
else fail "python3 not found (needed by the no_log gate)"; fi

# 10b. sshd validation and service handlers may be switched off in inventories/ci ONLY (the container has no sshd)
while IFS= read -r f; do
  rel=${f#"$unit"/}
  [[ $rel == inventories/ci/* || $rel == roles/*/meta/* ]] && continue
  grep -Eq "^[[:space:]]*base_hardening_sshd_validate_cmd:[[:space:]]*(\"\"|'')?[[:space:]]*(#.*)?\$" "$f" \
    && fail "$rel: base_hardening_sshd_validate_cmd must not be empty outside inventories/ci"
  grep -Eqi "^[[:space:]]*base_hardening_manage_services:[[:space:]]*[\"']?(false|no|off|0)[\"']?[[:space:]]*(#.*)?\$" "$f" \
    && fail "$rel: base_hardening_manage_services must not be false outside inventories/ci"
done < <(grep -rlE '^[[:space:]]*base_hardening_(sshd_validate_cmd|manage_services):' "$unit" --include='*.yml' --include='*.yaml' 2>/dev/null)

# 11. runbook
for s in "## Idempotence" "## Secrets" "## Rollback"; do
  has "$unit/RUNBOOK.md" "$s.*" || fail "RUNBOOK.md: section '$s' missing"
done

if [[ $fails -eq 0 ]]; then echo "infra-ansible-check: ok"; exit 0; fi
echo "infra-ansible-check: $fails failure(s)"; exit 1
