# infra/ansible

Pinned Ansible control-node tooling, one hardened example role and the gates around them.

| Piece | Where |
|---|---|
| tooling pins | `pyproject.toml` + `uv.lock` (ansible-core, ansible-lint, yamllint), `ci/uv-requirements.txt` (hash-pinned uv), `image.lock` + `Dockerfile` |
| lint | `.ansible-lint` (production profile, strict, offline, empty skip_list), `.yamllint` |
| role | `roles/base_hardening` (argument specs, no_log on the secret, explicit modes, FQCN) |
| inventories | `inventories/{dev,staging,prod,ci}/hosts.yml` + `group_vars/all/vars.yml` |
| collections | `requirements.yml`, exact `==` pins (empty today: the role needs only ansible.builtin) |
| gates | `make check-fast`, `make verify`, `make test` (see RUNBOOK.md) |

Molecule is NOT used: its docker driver needs the host's container engine socket from inside the test runner, which these
gates deliberately do not mount. Idempotence is `ci/idempotence.sh`: the playbook runs twice against the control container
itself (local connection) and the second run must report `changed=0`.

What the harness does NOT exercise: it runs as root inside a throwaway container over a LOCAL connection, so the SSH
transport, `become` (sudo) and host-key checking are never used by the gate. Inside that container `sshd -t` validation
and the sshd/sysctl reload handlers are switched off (`inventories/ci`), because there is no sshd and no service manager;
the shipped defaults keep both on. Their effect on a real host is not proven here.

The no_log and literal-secret gate (`scripts/infra_ansible_nolog.py`) is a text heuristic and a backstop, not a proof: secrets
belong in ansible-vault or a lookup, never in the tree (see the Secrets section of RUNBOOK.md, lines 22-24).
