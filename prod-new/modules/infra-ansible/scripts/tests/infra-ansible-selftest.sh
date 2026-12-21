#!/usr/bin/env bash
# Hermetic selftest of scripts/infra-ansible-check.sh and ci/idempotence.sh's recap parser.
# Provenance: candidate, ttl 2027-06-01 (derived from the module research note, no ratified clause yet).
# One mutation per rule on a scratch copy; each needs a GREEN control (the unmutated copy passes) and a real change.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
mod=$(cd "$here/../.." && pwd)
check=$mod/scripts/infra-ansible-check.sh
idem=$mod/infra/ansible/ci/idempotence.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/ia-selftest.XXXXXX")
trap 'rm -rf "$work"' EXIT
pass=0; bad=0
ok() { pass=$((pass + 1)); }
no() { bad=$((bad + 1)); echo "SELFTEST-FAIL: $*"; }

mkdir "$work/pristine"
cp -R "$mod/infra" "$mod/scripts" "$work/pristine/"
# GREEN control: the real module, and the pristine copy placed exactly as every mutant is (mutants are copies of it)
"$check" >/dev/null 2>&1 && ok || no "real module is not green"
bash "$work/pristine/scripts/infra-ansible-check.sh" "$work/pristine/infra/ansible" >/dev/null 2>&1 && ok || no "pristine copy is not green"

# grn <name> <snippet>: a legitimate change that must stay GREEN (false-positive control).
grn() {
  local name=$1 snippet=$2 d out
  d=$work/g-$name; mkdir "$d"; cp -R "$work/pristine/." "$d/"
  ( cd "$d/infra/ansible" && eval "$snippet" ) >/dev/null 2>&1
  if diff -rq "$work/pristine/infra" "$d/infra" >/dev/null 2>&1; then no "$name: change was a no-op"; return; fi
  out=$(bash "$d/scripts/infra-ansible-check.sh" "$d/infra/ansible" 2>&1) && ok || no "$name: false positive: $(echo "$out" | head -n 2 | tr '\n' '|')"
}
vf() { mkdir -p inventories/dev/group_vars/all; printf '%s\n' '---' "$1" > inventories/dev/group_vars/all/extra.yml; }
f_filter() { vf "db_password: '{{ \"hunter2\" | string }}'"; }
f_around() { vf "db_password: \"x{{ '' }}hunter2\""; }

f_defl() { vf "db_password: \"{{ lookup('ansible.builtin.env', 'X') | default('hunter2') }}\""; }
f_defv() { vf "db_password: \"{{ vault_db_password | default('changeme') }}\""; }
f_tern() { vf "db_password: \"{{ 'hunter2' if prod else vault_db_password }}\""; }

# mut <name> <expected-message-substring> <mutation shell snippet, cwd = unit copy>
mut() {
  local name=$1 want=$2 snippet=$3 d out
  d=$work/m-$name
  mkdir "$d"; cp -R "$work/pristine/." "$d/"
  local unit=$d/infra/ansible
  ( cd "$unit" && eval "$snippet" ) >/dev/null 2>&1
  if diff -rq "$work/pristine/infra" "$d/infra" >/dev/null 2>&1; then no "$name: mutation changed nothing"; return; fi
  local _p0=$pass
  out=$(bash "$d/scripts/infra-ansible-check.sh" "$unit" 2>&1)
  if [[ $? -ne 0 && $out == *"$want"* ]]; then ok; else no "$name: expected RED with '$want', got: $(echo "$out" | head -n 2 | tr '\n' '|')"; fi
  (( pass > _p0 )) && echo "MUTATION-RED: $name"
}

mut hostkey "host_key_checking must be True" "sed -i.bak 's/^host_key_checking = True/host_key_checking = False/' ansible.cfg && rm ansible.cfg.bak"
mut retry "retry_files_enabled must be False" "sed -i.bak 's/^retry_files_enabled = False/retry_files_enabled = True/' ansible.cfg && rm ansible.cfg.bak"
mut syslog "no_target_syslog must be False" "sed -i.bak 's/^no_target_syslog = False/no_target_syslog = True/' ansible.cfg && rm ansible.cfg.bak"
mut sshstrict "weakens StrictHostKeyChecking" "sed -i.bak 's/StrictHostKeyChecking=yes/StrictHostKeyChecking=no/' ansible.cfg && rm ansible.cfg.bak"
mut profile "profile must be production" "sed -i.bak 's/^profile: production/profile: moderate/' .ansible-lint && rm .ansible-lint.bak"
mut strict "strict must be true" "sed -i.bak 's/^strict: true/strict: false/' .ansible-lint && rm .ansible-lint.bak"
mut offline "offline must be true" "sed -i.bak 's/^offline: true/offline: false/' .ansible-lint && rm .ansible-lint.bak"
mut skiplist "skip_list must be the empty list" "sed -i.bak 's/^skip_list: \[\]/skip_list: [fqcn]/' .ansible-lint && rm .ansible-lint.bak"
mut warnlist "warn_list must be the empty list" "sed -i.bak 's/^warn_list: \[\]/warn_list: [name]/' .ansible-lint && rm .ansible-lint.bak"
mut yl-extends ".yamllint must extend default" "sed -i.bak 's/^extends: default/extends: relaxed/' .yamllint && rm .yamllint.bak"
mut yl-octal "octal-values rules missing" "sed -i.bak 's/forbid-implicit-octal: true/forbid-implicit-octal: false/' .yamllint && rm .yamllint.bak"
mut req-range "is not an exact pin" "printf '%s\n' '---' 'collections:' '  - name: ansible.posix' '    version: \">=1.0.0\"' > requirements.yml"
mut req-unpinned "every entry needs a pin" "printf '%s\n' '---' 'collections:' '  - name: ansible.posix' > requirements.yml"
mut req-missing "requirements.yml missing" "rm requirements.yml"
mut uv-hash "no sha256 hashes" "sed -i.bak 's/--hash=sha256:/--hash=md5:/' ci/uv-requirements.txt && rm ci/uv-requirements.txt.bak"
mut uv-pin "uv must be pinned" "sed -i.bak 's/^uv==/uv>=/' ci/uv-requirements.txt && rm ci/uv-requirements.txt.bak"
mut lock-missing "uv.lock missing" "rm uv.lock"
mut dep-unpinned "ansible-core must be pinned" "sed -i.bak 's/ansible-core==/ansible-core>=/' pyproject.toml && rm pyproject.toml.bak"
mut age "exclude-newer" "sed -i.bak '/^exclude-newer/d' pyproject.toml && rm pyproject.toml.bak"
mut from-tag "not pinned by sha256 digest" "sed -i.bak 's/@sha256:[0-9a-f]*//' Dockerfile && rm Dockerfile.bak"
mut from-drift "differs from image.lock" "sed -i.bak '/^FROM/s/sha256:./sha256:0/' Dockerfile && rm Dockerfile.bak"
mut argspec "argument_specs.yml missing" "rm roles/base_hardening/meta/argument_specs.yml"
mut inv-hosts "inventories/prod/hosts.yml missing" "rm inventories/prod/hosts.yml"
mut inv-gv "inventories/staging/group_vars missing" "rm -r inventories/staging/group_vars"
mut vault-clear "vault file is not encrypted" "printf 'db_password: hunter2\n' > inventories/prod/group_vars/all/vault.yml"
mut noqa "noqa / ansible-lint ignore" "printf '%s\n' '# noqa: fqcn' >> roles/base_hardening/tasks/main.yml"
mut privkey "private key material" "printf -- '-----BEGIN %s-----\n' 'RSA PRIVATE KEY' > roles/base_hardening/templates/k.j2"
mut yaml-ext "playbooks must use the .yml extension" "cp playbooks/site.yml playbooks/other.yaml"
mut nolog "task carries a secret but has no" "sed -i.bak '/^  no_log: true/d' roles/base_hardening/tasks/main.yml && rm roles/base_hardening/tasks/main.yml.bak"
mut secret-default "holds a literal value" "sed -i.bak 's/^base_hardening_api_token: \"\"/base_hardening_api_token: hunter2/' roles/base_hardening/defaults/main.yml && rm roles/base_hardening/defaults/main.yml.bak"
mut runbook "RUNBOOK.md: section '## Idempotence' missing" "sed -i.bak 's/^## Idempotence/## Other/' RUNBOOK.md && rm RUNBOOK.md.bak"
mut nolog-new-task "task carries a secret but has no" "printf '%s\n' '' '- name: Call the API' '  ansible.builtin.uri:' '    url: https://example.invalid' '    headers:' '      Authorization: \"Bearer {{ base_hardening_api_token }}\"' >> roles/base_hardening/tasks/main.yml"

# The seven secret shapes the first version of the no_log gate missed (each one a literal or an unguarded secret).
mut leak-become-pass "holds a literal value" "mkdir -p inventories/dev/host_vars && printf '%s\n' '---' 'ansible_become_pass: hunter2' > inventories/dev/host_vars/dev-host-1.yml"
mut leak-ssh-pass "holds a literal value" "printf '%s\n' '---' 'ansible_ssh_pass: hunter2' > inventories/dev/group_vars/all/ssh.yml"
mut leak-block-scalar "holds a literal value" "printf '%s\n' '---' 'db_password: |' '  hunter2' > inventories/dev/group_vars/all/db.yml"
mut leak-jinja-literal "holds a literal value" "printf '%s\n' '---' 'pw: \"{{ '\\''lit'\\'' }}\"' > inventories/dev/group_vars/all/pw.yml"
mut leak-dict-key "task carries a secret but has no" "printf '%s\n' '' '- name: Call the API' '  ansible.builtin.uri:' '    url: https://example.invalid' '    headers:' '      X-Api-Key: \"{{ k }}\"' >> roles/base_hardening/tasks/main.yml"
mut leak-loop-var "task carries a secret but has no" "printf '%s\n' '' '- name: Call the API per credential' '  ansible.builtin.uri:' '    url: https://example.invalid' '    headers:' '      Authorization: \"Bearer {{ cred }}\"' '  loop: [a, b]' '  loop_control:' '    loop_var: cred' >> roles/base_hardening/tasks/main.yml"
mut leak-yaml-ext "task carries a secret but has no" "printf '%s\n' '---' '- name: Call the API' '  ansible.builtin.uri:' '    url: https://example.invalid' '    headers:' '      Authorization: \"Bearer {{ base_hardening_api_token }}\"' > roles/base_hardening/tasks/leak.yaml"

# Validation / reload handlers may be disabled in inventories/ci only.
mut prod-validate-off "must not be empty outside inventories/ci" "printf 'base_hardening_sshd_validate_cmd: \"\"\\n' >> inventories/prod/group_vars/all/vars.yml"
mut prod-services-off "must not be false outside inventories/ci" "printf 'base_hardening_manage_services: false\\n' >> inventories/prod/group_vars/all/vars.yml"
mut defaults-validate-off "must not be empty outside inventories/ci" "sed -i.bak 's|^base_hardening_sshd_validate_cmd: .*|base_hardening_sshd_validate_cmd: \"\"|' roles/base_hardening/defaults/main.yml && rm roles/base_hardening/defaults/main.yml.bak"
# A literal secret fails even under no_log; run-together names and environment secrets count.
mut setfact-literal-nolog "holds a literal value" "printf '%s\\n' '' '- name: Remember' '  ansible.builtin.set_fact: {db_password: hunter2}' '  no_log: true' >> roles/base_hardening/tasks/main.yml"
mut play-vars-literal-nolog "holds a literal value" "printf '%s\\n' '  no_log: true' '  vars:' '    db_password: hunter2' >> playbooks/site.yml"
mut runtogether-name "holds a literal value" "printf 'base_hardening_dbpassword: hunter2\\n' >> roles/base_hardening/defaults/main.yml"
mut env-literal-nolog "holds a literal value" "printf '%s\\n' '' '- name: Dump' '  ansible.builtin.command: pg_dump' '  changed_when: true' '  no_log: true' '  environment:' '    PGPASSWORD: hunter2' >> roles/base_hardening/tasks/main.yml"
mut env-jinja-no-nolog "task carries a secret but has no" "printf '%s\\n' '' '- name: Dump' '  ansible.builtin.command: pg_dump' '  changed_when: true' '  environment:' '    PGPASSWORD: \"{{ pg }}\"' >> roles/base_hardening/tasks/main.yml"

# Literals dressed as expressions stay RED; legitimate config that merely contains a secret word stays GREEN.
mut jinja-literal-filter "holds a literal value" f_filter
mut jinja-literal-around "holds a literal value" f_around
grn ok-ttl "vf 'token_ttl_seconds: 300'"
grn ok-rotation "vf 'secret_rotation_days: 90'"
grn ok-enabled "vf 'ssh_password_authentication_enabled: false'"
grn ok-helper "vf 'credential_helper: store'"
grn ok-mode "vf 'workdir_pwd_mode: \"0750\"'"
# The value is a real Jinja lookup (an expression, not a literal); the control below swaps it for a literal and must go RED.
f_tmpl_ok() { vf "Authorization: \"Bearer {{ lookup('ansible.builtin.env', 'X') }}\""; }
f_tmpl_lit() { vf 'Authorization: "Bearer hunter2"'; }
grn ok-template f_tmpl_ok
mut template-literal "holds a literal value" f_tmpl_lit
mut default-lookup-literal "holds a literal value" f_defl
mut default-var-literal "holds a literal value" f_defv
mut ternary-literal "holds a literal value" f_tern

# Recap parser (ci/idempotence.sh): control green, three mutants RED.
redr() { bash "$idem" assert-recap "$@" 2>&1 || true; }
recap() { printf 'PLAY RECAP ***\nhost-a : ok=5 changed=%s unreachable=%s failed=%s skipped=0 rescued=0 ignored=0\n' "$1" "$2" "$3" > "$work/recap"; }
recap 0 0 0; bash "$idem" assert-recap "$work/recap" >/dev/null 2>&1 && ok || no "recap control (changed=0) not green"
recap 2 0 0; if [[ $(redr "$work/recap") == *"not idempotent"* ]]; then ok; else no "recap changed=2 not RED"; fi
recap 0 0 1; if [[ $(redr "$work/recap") == *"failed/unreachable"* ]]; then ok; else no "recap failed=1 not RED"; fi
recap 0 1 0; if [[ $(redr "$work/recap") == *"failed/unreachable"* ]]; then ok; else no "recap unreachable=1 not RED"; fi
recap 0 0 0; if [[ $(redr "$work/recap" --expect-changes) == *"drift detector is blind"* ]]; then ok; else no "blind drift not RED"; fi
recap 3 0 0; bash "$idem" assert-recap "$work/recap" --expect-changes >/dev/null 2>&1 && ok || no "drift control (changed=3) not green"
printf 'no recap here\n' > "$work/recap"; if [[ $(redr "$work/recap") == *"no PLAY RECAP"* ]]; then ok; else no "missing recap not RED"; fi

echo "infra-ansible-selftest: $pass ok, $bad failed"
[[ $bad -eq 0 ]]
