# Document templates

Blank forms for the three documents a repo at the standard keeps by hand.
None of them is filled in here; a scaffold copies the form and a person (or
agent) fills it, and the filled copy is what the checker judges.

| form | copy to | checker kind |
|---|---|---|
| `adr/0000-template.md` (+ `adr/README.md`) | `docs/adr/NNNN-slug.md` | `adr` |
| `pull_request_template.md` | `.github/pull_request_template.md` (the checklist body of each PR) | `pr` |
| `alert-runbook.md` | `docs/RUNBOOK.md` (one entry per alert) | `runbook` |

Placeholders are written `{{like this}}`. The checker
`scripts/doc-template-check.py` fails on any placeholder left in a filled
copy, a missing or empty required section, an ADR status outside the allowed
set, and (kind `alerts`) an alert rule with no resolvable runbook link.

## The alert rule

Every alert rule a module or service ships carries an annotation
`runbook: "<path>/RUNBOOK.md#<anchor>"` whose anchor is the lowercased heading
of an entry in that runbook. Check it with
`python3 -I -B scripts/doc-template-check.py alerts RULES.yml --runbook RUNBOOK.md`.

## How a scaffold uses the checker

The templates are blank by definition, so the gate is run on the OUTPUT: the
scaffolded repo runs the checker on `docs/adr/*.md` (kind `adr`) and on the
alert rules against `docs/RUNBOOK.md` in its verify step; the PR body is
checked by CI against the PR description file (kind `pr`). Wiring that into
`prod-new/template/` changes the vended digest and needs a human-acknowledged
bump, so it is a separate change.
