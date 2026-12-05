# infra-ansible research note (2026-12-04)

Unit: infra / ansible, path `infra/ansible`. Budget-capped research: 30 tool calls, no host-heavy tools run.
Everything below was fetched on 2026-12-04 unless marked UNVERIFIED.

## 1. Sources

| URL | Taken from it |
|---|---|
| https://pypi.org/project/ansible-core/ | latest 2.22.1, released 2026-11-30, Requires Python >=3.13 |
| https://docs.ansible.com/ansible/latest/reference_appendices/release_and_maintenance.html | ansible-core cadence (May/Nov, patch every 4 weeks) and the support table in section 2 |
| https://pypi.org/pypi/ansible-lint/json | ansible-lint 26.12.0 (calver YY.MM.patch); requires_dist `ansible-core!=2.17.*,>=2.16.19` (no upper bound), python >=3.11 (python floor read from the molecule page, see below; the lint page did not state its own python floor: UNVERIFIED for lint) |
| https://pypi.org/pypi/molecule/json | molecule 26.12.0 uploaded 2026-12-02, python >=3.11, `ansible-compat>=25.1.4`, `ansible-core!=2.17.*,>=2.16.19` |
| https://github.com/ansible/molecule/releases | v26.12.0 (02 Dec), v26.11.1 (25 Nov), v26.11.0 (05 Nov): active; ansible-core 2.17.x excluded for a CVE |
| https://pypi.org/pypi/molecule-plugins/json | molecule-plugins 26.11.0 (2026-11-02), python >=3.10, extras `docker` (docker>=4.3.1, requests, selinux) and `podman` (no extra deps) |
| https://github.com/ansible-community/molecule-plugins | drivers: azure, containers, docker, ec2, gce, openstack, podman, vagrant; no deprecation notice |
| https://docs.ansible.com/projects/molecule/ | "supports only the latest two major versions of Ansible (N/N-1)" |
| https://docs.ansible.com/projects/molecule/configuration/ | default `test_sequence` includes `idempotence` after `converge`; `default` driver is the delegated one; verifier default `ansible` (testinfra no longer default since 3.0); `molecule-idempotence-notest` tag |
| https://docs.ansible.com/projects/lint/profiles/ | exact rule ids per profile (section 5) |
| https://redhat-cop.github.io/automation-good-practices/ | structure, naming, idempotency, check mode, secrets headings (section 11). Testing/CI sections only seen as headings: UNVERIFIED in detail |
| https://docs.ansible.com/ansible/latest/collections_guide/collections_installing.html | requirements.yml keys `name,version,signatures,source,type`; `--keyring`, `--required-valid-signature-count`, `GALAXY_REQUIRED_VALID_SIGNATURE_COUNT` |
| https://galaxy.ansible.com/api/v3/plugin/ansible/content/published/collections/index/devsec/hardening/ | devsec.hardening highest version 11.0.0, updated 2026-10-05, not deprecated |
| https://github.com/dev-sec/ansible-collection-hardening | collection `devsec.hardening`; roles os_hardening, ssh_hardening, nginx_hardening, mysql_hardening (apache/windows in progress, not working); Ansible >= 2.16 |
| https://github.com/ansible-lockdown | CIS remediation roles: RHEL8/9/10, UBUNTU22/24/26, DEBIAN11/12/13, Amazon2/2023, SUSE15/16, Windows; MIT, MindPoint Group sponsored, paid enterprise support exists; per-role CIS benchmark version not stated on the org page |
| https://docs.ansible.com/projects/builder/en/latest/definition/ | execution-environment.yml `version: 3` schema |
| https://pypi.org/pypi/ansible-builder/json | ansible-builder 3.2.0 (2026-10-13), python >=3.11 |
| https://pypi.org/pypi/yamllint/json | yamllint 1.38.0 (2026-01-13), python >=3.10 |
| `git show origin/master:prod-new/modules/service-python/template/{ci/uv-requirements.txt,pyproject.toml,Makefile}` | repo pinning pattern, section 2 |

## 2. Pinned versions

| Tool | Pin | Support window / note |
|---|---|---|
| ansible-core | **2.21.x** recommended (patch: resolve with `uv lock`, UNVERIFIED which patch); 2.22.1 is the newest | 2.21: GA May 2026, critical to Nov 2026, security to May 2027, EOL Nov 2027, control Python 3.12-3.14. 2.22: GA Nov 2026, EOL May 2028, control Python 3.13-3.15, target Python 3.9-3.15. 2.20 EOL May 2027. 2.17 and older EOL (and 2.17.* is excluded by lint/molecule for a CVE) |
| ansible-lint | 26.12.0 | calver; accepts ansible-core >=2.16.19 except 2.17.* |
| molecule | 26.12.0 (2 days old; 26.11.1, 9 days, is the safer age-gated pick) | python >=3.11 |
| molecule-plugins[docker] | 26.11.0 | |
| yamllint | 1.38.0 | |
| ansible-builder | 3.2.0 | optional EE tier |
| uv | 0.13.7, installed from `ci/uv-requirements.txt` with `--require-hashes --only-binary=:all:` | copy of service-python, same file shape |

Decision on the ansible-core line: 2.22.1 is 4 days old. service-python-style "minimum release age" (2 weeks, via `exclude-newer`
in `[tool.uv]`) would exclude it, so the module ships 2.21.x on Python 3.13 (inside both 2.21 and 2.22 ranges, so the later bump is a
one-line change). Bump to 2.22 once the age gate admits a 2.22.x patch.

Container: control-node image built from `python:3.13-slim-bookworm` (digest: to be pinned; I did not fetch it). The Dockerfile
copies `ci/uv-requirements.txt`, installs uv hash-pinned, then `uv sync --locked`. Lockfile `uv.lock` committed;
`pyproject.toml` with `requires-python = ">=3.13,<3.14"`, `[tool.uv] exclude-newer` set as in service-python (read the
exact key at `pyproject.toml:29` on origin/master before copying).

Molecule scenarios need a container engine inside the test runner. Image for the instances under test: a systemd-capable
distro image (digest: to be pinned). Mind: docker-in-docker means the molecule step runs on the CI host's engine, not inside the
control container, unless the socket is mounted.

## 3. Layout

```
infra/ansible/
  pyproject.toml  uv.lock  ansible.cfg  .ansible-lint  .yamllint
  requirements.yml                # collections, pinned ==, signatures where the publisher offers them
  collections/ansible_collections/<ns>/<name>/   # the local collection (good-practices 5.1: collection at type/landscape level)
    galaxy.yml  README.md  LICENSE  meta/runtime.yml
    roles/<function>/{tasks,defaults,vars,handlers,templates,meta/{main.yml,argument_specs.yml},molecule/default/{molecule.yml,converge.yml,verify.yml}}
  playbooks/site.yml  playbooks/<verb-noun>.yml    # minimal: a list of roles, no mixed roles+tasks
  inventories/{dev,staging,prod}/{hosts.yml,group_vars/{all,<group>}/{vars.yml,vault.yml?},host_vars/}
  scripts/{lint-check.sh,idempotence-check.sh,collections-check.sh,secrets-check.sh}  scripts/tests/*-selftest.sh
  Dockerfile  ci/uv-requirements.txt
  execution-environment.yml  (optional, tier-gated)
  RUNBOOK.md
```

Rules taken from good-practices: role vars prefixed with the role name (4.1.4), `__` for internal vars, `meta/argument_specs.yml`
on every role (4.1.20, fails fast), inventory directories with `group_vars/`+`host_vars/` (7.3), no extra-vars defining desired
state (7.6), playbooks named verb-noun (3.3). `ansible.cfg`: `inventory = inventories/dev`, `collections_path`, `stdout_callback = yaml`
or `default` with `result_format=yaml` (name varies by core version: UNVERIFIED), `host_key_checking = True`, `retry_files_enabled = False`,
`no_target_syslog = False`, `forks`/`timeout` explicit.

requirements.yml:

```yaml
collections:
  - name: ansible.posix
    version: "==X.Y.Z"
  - name: community.general
    version: "==X.Y.Z"
  - name: devsec.hardening
    version: "==11.0.0"
```
Use `==` exact pins (ranges are valid but not reproducible; prereleases skipped unless `==`). Signatures: Galaxy-distributed
collections can verify via `--keyring <kbx>` and `--required-valid-signature-count +1` (the `+` makes "no signature" a failure);
git/tarball sources are never signature-checked. Whether each wanted collection publishes signatures is UNVERIFIED, so the gate
fails closed only where the keyring is shipped, and otherwise relies on exact pins plus `ansible-galaxy collection verify`.
Version values above are placeholders: I fetched only devsec.hardening 11.0.0.

## 4. Secure defaults

- Secrets never in git unless vault-encrypted (good-practices 14.1). Two tiers: `ansible-vault` files (`vault.yml` per group, `--vault-id` from a
  file or script outside the repo; CI gate asserts every `vault.yml` begins with `$ANSIBLE_VAULT;`), or an external lookup
  (`community.hashi_vault.hashi_vault`, `community.general.onepassword`, `amazon.aws.aws_secret`, env lookup) which keeps nothing in git.
  Default for the module: vault for local and test, lookup for prod; both end in `no_log: true`.
- `no_log: true` on every task whose args or registered result carry a secret (user password, `uri` with a token, `shell` with a credential).
  Gate: a grep selftest that fails when a task using `password|token|secret|key` in `ansible.builtin.user|uri|shell|command`
  lacks `no_log`. A heuristic: it flags, a human decides.
- Least privilege: `become` per task or play, not global; `ansible.builtin.file` with explicit `mode:` (risky-file-permissions).
- Supply chain: uv lock, hash-pinned uv, exact collection pins, minimum release age, `--require-hashes` where wheels allow.
- Host-key checking on; SSH via `ssh_args` with `StrictHostKeyChecking` not `no`.

## 5. ansible-lint production profile (exact ids from the profiles page)

Profiles are cumulative: min, basic, moderate, safety, shared, production.
- min: internal-error, load-failure, parser-error, syntax-check.
- basic: command-instead-of-module, command-instead-of-shell, deprecated-bare-vars, deprecated-local-action, deprecated-module, inline-env-var, key-order, literal-compare, jinja, no-free-form, no-jinja-when, no-tabs, partial-become, playbook-extension, role-name, schema, name, var-naming, yaml.
- moderate: name[template], name[imperative], name[casing], spell-var-name.
- safety: avoid-implicit, latest, package-latest, risky-file-permissions, risky-octal, risky-shell-pipe.
- shared: galaxy, ignore-errors, layout, meta-incorrect, meta-no-tags, meta-video-links, meta-version, meta-runtime, no-changed-when, no-handler, no-relative-paths, max-block-depth, max-tasks, unsafe-loop.
- production: avoid-dot-notation, sanity, fqcn, import-task-no-when, meta-no-dependencies, single-entry-point, use-loop.
(The page notes some entries link to GitHub issues, i.e. may not be implemented; so claim only what `ansible-lint -P`/`-L` in the pinned
container lists. UNVERIFIED by execution.)

`.ansible-lint`: `profile: production`, `strict: true` (warnings fail), `offline: true` (no Galaxy fetch in the gate, collections come
from the lockfile-pinned install), `exclude_paths: [.cache/, molecule/*/cache]`, `warn_list: []`, `skip_list: []` empty; no `# noqa`
without an ADR line (gate greps `noqa` count against a ratchet file). `enable_list: [no-same-owner, args]` optional opt-in rules (names
UNVERIFIED, check `-L`).

yamllint (`.yamllint`, ansible-lint's documented compatible form): `extends: default`; `rules: line-length: {max: 160, level: warning}`;
`truthy: {allowed-values: ["true","false"], check-keys: false}`; `comments: {min-spaces-from-content: 1}`; `comments-indentation: false`;
`braces: {max-spaces-inside: 1}`; `octal-values: {forbid-implicit-octal: true, forbid-explicit-octal: true}`. The octal rules
pair with ansible-lint risky-octal. Exact option names: from yamllint docs from memory, UNVERIFIED this session.

## 6. Idempotence as a gate

Two layers.
1. Molecule: `idempotence` is in the default test sequence after `converge` (docs, section 1). It fails the scenario when the second run
   reports any change. Escape hatch tags `molecule-idempotence-notest`/`notest` exist; the gate counts them with a ratchet (default 0)
   so the escape hatch cannot silently grow.
2. Script `scripts/idempotence-check.sh` for playbook level, independent of molecule: run `ansible-playbook site.yml` twice against a
   container target, parse the PLAY RECAP of run 2, assert `changed=0` and `failed=0` and `unreachable=0` for every host
   (`ANSIBLE_STDOUT_CALLBACK=json` or the recap regex). Mutation: add `ansible.builtin.command: date` without `changed_when` to a role
   (lint no-changed-when RED and idempotence RED); or a template that embeds `{{ ansible_date_time.iso8601 }}` (idempotence RED only).
   Note: a run-2 `changed=0` proves idempotence of what ran, not that the role is correct.

## 7. Molecule: is it maintained in 2026

Yes. molecule 26.12.0 on 2026-12-02, three releases in five weeks, dependency bots active, security exclusion of ansible-core 2.17.x.
Docker/podman drivers live in `molecule-plugins` (26.11.0 on 2026-11-02, README lists docker and podman, no deprecation notice).
The molecule docs also mention create/destroy playbooks for docker/podman bundled with molecule; which is current is ambiguous in
the docs I read, so install `molecule-plugins[docker]` and let the first container run in the build confirm the driver name
(`driver: {name: docker}`): UNVERIFIED by execution. Molecule supports only the latest two major Ansible versions, so the ansible-core pin and the molecule pin move together.
Alternatives if molecule breaks: `ansible-test` (collections only, sanity/units/integration), plain `docker run` + `ansible-playbook`
twice (the section 6 script already does this and is the fallback gate), `pytest-testinfra`/`goss` for verification
(testinfra is no longer molecule's default verifier; the default is `ansible`, so write `verify.yml` with `ansible.builtin.assert`).

## 8. Check and diff mode in CI

- `ansible-playbook --check --diff` against a converged container: asserts no drift (check mode must report changed=0 after a real run;
  good-practices 4.1.8 says roles must not fail in check mode or report false changes). Tasks that cannot run in check mode
  (`command`/`shell`) need `check_mode: false` or `ansible.builtin.command` with `creates`/`removes`; mark with a reason.
- Real hosts: `--check --diff` is a preview, not proof; modules that do not support check mode skip silently. Never the sole gate on prod.
- Mutation: change a file on the converged container by hand, run `--check`: must report changed>=1 (proves the drift detector is live).

## 9. Hardening

- **devsec.hardening 11.0.0** (dev-sec.io): role-level, Galaxy-published, versioned, Ansible >=2.16, covers os_hardening and ssh_hardening
  (plus nginx and mysql). Reference this first: pinnable in requirements.yml, tested by its own project, no per-benchmark licensing question.
- **ansible-lockdown CIS roles** (MIT, MindPoint Group): per-OS (RHEL8-10, UBUNTU22/24/26, DEBIAN11-13, ...). Reference as the
  benchmark-compliance path when an auditor requires a named CIS level. Distributed as git repos (not signature-verifiable via galaxy),
  so pin to a commit SHA in requirements.yml (`type: git`, `version: <sha>`). CIS benchmark version per role is not on the org page:
  UNVERIFIED, read the role's README before claiming a level.
- Decision: the generated module vendors neither; it ships a thin wrapper role `hardening` that includes devsec's roles with explicit
  variables, and documents lockdown as an opt-in tier. CIS Benchmarks themselves are a paper to cite (section 10); I did not fetch cisecurity.org.
- Hardening applies to real OS images (sysctl, sshd, auditd, systemd): container tests prove the tasks run and are idempotent,
  not that the kernel parameters took effect.

## 10. Papers and standards

- CIS Benchmarks (per OS): the control catalogue the lockdown roles implement; implies level 1 vs 2 variables and an exception list with reasons.
- DevSec hardening framework: baseline for ssh/os; implies variable overrides must be reviewed, not copied.
- Red Hat CoP automation-good-practices: structure, naming, idempotency, check mode, argument specs (section 11).
- NIST SP 800-123 / CIS controls on config management: UNVERIFIED, not fetched; omit from the shipped docs unless fetched later.
- Ansible release policy: support windows (section 2) imply a dated bump task and a gate that fails when the pinned core is past EOL.

## 11. Red Hat good-practices rules adopted

Collections at type/landscape level; roles by function not by software; Galaxy skeleton; role-prefixed vars; `argument_specs.yml`;
minimal playbooks; structured inventory; single source of truth for inventory data; As-Is vs To-Be separate; `changed_when` on `command`;
no secrets in git. Not read (truncated): the FQCN, testing and CI/CD bodies. Treat those as UNVERIFIED beyond headings.

## 12. Execution environments (optional tier)

`ansible-builder` 3.2.0, `execution-environment.yml` with `version: 3`: `images.base_image.name` (pin by digest, to be pinned),
`dependencies.{ansible_core.package_pip, ansible_runner.package_pip, galaxy, python, system}`, `options.tags`,
`additional_build_steps.append_final` (no `USER` directive). Value: one pinned runtime for CI and AAP/runner. Cost: a second image
to keep in step with the uv lock. Recommendation: the uv-lock control container is the default (hermetic, one source of truth);
generate the EE only when `production.yaml` declares an AAP/runner consumer. Gate: EE `ansible_core.package_pip` pin must equal the
uv.lock ansible-core version (script compares; mutation: bump one only).

## 13. Hermetic in CI vs real hosts

Hermetic (container, no network beyond package mirrors): yamllint, ansible-lint (production, offline), `ansible-playbook --syntax-check`
per playbook and inventory (`ansible-inventory --list` per environment), requirements.yml pin check, vault-header check, molecule
(docker driver) converge + idempotence + verify, check/diff drift on the container, EE build.
Needs real hosts or accounts: real SSH reachability and host keys, systemd/kernel behaviour (sysctl, auditd, reboot flows),
cloud dynamic inventory plugins, vault/secret-manager access, real package repositories and OS versions beyond the test image,
AAP/Tower job execution, CIS audit scoring.

## 14. Proposed module files: gate and mutation

| File | Gate | Mutation that turns it RED |
|---|---|---|
| `pyproject.toml`, `uv.lock` | `uv sync --locked` + lock-drift check | edit a dependency without relocking |
| `ci/uv-requirements.txt` | `--require-hashes` install | change one hash |
| `Dockerfile` | build + base-image digest pin check | replace digest with a tag |
| `ansible.cfg` | grep selftest (host_key_checking, no_target_syslog, retry files) | set `host_key_checking = False` |
| `.ansible-lint` | `ansible-lint` run + config check (profile production, strict, empty skip_list) | add a `skip_list` entry |
| `.yamllint` | `yamllint -s .` | introduce truthy `yes` or a tab |
| `requirements.yml` | collections-check: every entry `==` pinned, no `latest`/ranges, git entries SHA-pinned; `ansible-galaxy collection install -r` offline from a cache | change a version to `>=` |
| `collections/.../galaxy.yml`, `meta/runtime.yml` | lint `galaxy`, `meta-runtime` | remove `requires_ansible` |
| `roles/*/tasks` | ansible-lint (fqcn, no-changed-when, risky-file-permissions, name[casing], risky-shell-pipe, latest) | use `copy:` short name; `command` without `changed_when`; `file` without `mode`; `state: latest` |
| `roles/*/meta/argument_specs.yml` | lint + a check every role has one and molecule converge passes bad input RED | delete the file; pass a wrong type |
| `roles/*/molecule/default/*` | molecule test (converge, idempotence, verify) | add a non-idempotent task; break the verify assert |
| `playbooks/*.yml` | `--syntax-check`; lint `playbook-extension`, `single-entry-point` | rename to `.yaml`; syntax error |
| `inventories/<env>/` | `ansible-inventory --list` per env; vault-header check; no plaintext secret grep | commit `vault.yml` unencrypted; remove a group_vars file the playbook needs |
| `scripts/idempotence-check.sh` | its selftest with a mutant role | role with `command: date` |
| `scripts/secrets-check.sh` | selftest: planted `password: hunter2` | plant it; remove `no_log` |
| `execution-environment.yml` | `ansible-builder` build + core-pin equality (optional) | desync the core pin |
| `RUNBOOK.md` | presence + section check | delete a section |

## 15. NOT provable locally

Real SSH/PKI and host keys; kernel/systemd-level hardening effect; CIS audit result on a real image; cloud inventory;
production vault/secret manager; reboot and rolling-update behaviour; AAP execution; the exact patch of ansible-core 2.21.x and the
signatures state of third-party collections (not fetched); whether the molecule docker driver works unmodified on the CI runner
(not executed).
