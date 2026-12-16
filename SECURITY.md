# Security policy

## Reporting a vulnerability

Report it privately. Do not open a public issue or pull request for a vulnerability.

Use GitHub's private vulnerability reporting for this repository: the **Security** tab, then **Report a vulnerability**
(a draft security advisory visible only to the maintainer). If that option is not shown, open a public issue that says only
"security contact requested", with no details, and the maintainer will arrange a private channel.

Include what is affected, steps to reproduce, and the impact you expect. Expect an acknowledgement within a few days.

## Supported versions

Only `master` is supported. There are no release branches; a fix lands on `master`.

## Scope

In scope:

- the skills (`skills/`, agent definitions and their scripts);
- the scaffolding and templates (`prod-new/`) and the code they generate;
- CI and automation (`.github/`, `scripts/`), including anything that could leak a secret, run untrusted input, or weaken a gate.

Out of scope: vulnerabilities in third-party tools or services the repo only invokes (report those upstream), and
findings that need an already-compromised maintainer machine.
