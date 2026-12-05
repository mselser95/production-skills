# Ansible unit runbook

Control node: the `infra-ansible-tools` image (`make image`), built from `Dockerfile` and `uv.lock`.
Nothing else is assumed on the host.

## Gates

- `make check-fast`: static check, yamllint, ansible-lint (production profile, strict, offline), syntax check per inventory.
- `make verify`: check-fast plus lock consistency and an inventory listing per environment.
- `make test`: idempotence and drift in a container (see below).

## Idempotence

`ci/idempotence.sh run` applies `playbooks/site.yml` to the container itself (local connection) twice. The second run must
report `changed=0 failed=0 unreachable=0`. It then edits a managed file by hand and runs `--check --diff`, which must
report `changed>=1` (proves the drift detector is live). A task that cannot be idempotent (`command`, `shell`) needs
`changed_when` and, where it cannot run in check mode, `check_mode: false` with a comment saying why.
Not proven: kernel and systemd effect (sysctl values applied, sshd reloaded), real SSH reachability.

## Secrets

No secret is committed in clear text. Use an encrypted `vault.yml` per group (`ansible-vault`, vault id outside the repo; the
check refuses a `vault*.yml` that does not start with `$ANSIBLE_VAULT;`) or a lookup (env, secret manager). Every task that
carries a secret has `no_log: true`; every role option that holds one has `no_log: true` in `argument_specs.yml`.

## Bumping versions

1. ansible-core, ansible-lint, yamllint: edit `pyproject.toml`, move `exclude-newer` to a date at least 7 days in the past,
   run `uv lock` in the container, commit `uv.lock`.
2. Base image: `docker buildx imagetools inspect <tag>`, put the INDEX digest in `image.lock` and the `Dockerfile`.
3. Collections: exact `==X.Y.Z` in `requirements.yml` only.
ansible-core 2.21 receives security fixes until 2027-05 and ends in 2027-11 (release page, 2026-12-04): schedule the move to 2.22.

## Rollback

Roles are declarative: roll back by re-applying the previous git revision of the playbook and inventory. A hardening drop-in
that locks you out of SSH (PermitRootLogin, PasswordAuthentication) needs console access to undo: stage changes on `dev` first.
