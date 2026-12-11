#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: send an SMS to the user for a login from a new device, through a new SMS provider
tier: 1
services: [accounts]
capabilities:
  touched:
    - id: sms-sender
      class: PROPOSED external_effect (not ratified: a human confirms the class before any obligation is derived)
      declared: NEW
  obligations: []   # none derived: a NEW capability's class is a human call, so this stays empty until it is ratified
invariants:
  - INV-EMAIL-UNIQUE
  - INV-PASSWORD-NEVER-LOGGED
required_evidence:
  gates: [cheap gate, presubmit]
  signals: []
constraints:
  - no phone number or message body in logs (INV-PASSWORD-NEVER-LOGGED applies to codes)
do_not_touch:
  - verification/ratified/**
  - CI config
approval:
  approved_by: pending
# STOP: declared NEW is a semantic declaration. A human ratifies the capability and its class (proposed: external_effect) before obligations are derived or any task is dispatched.
# change-plan.yaml
semantic_events: [introduces_external_effect, introduces_dependency]
files:
  - {path: internal/accounts/newdevice.go, action: create, zone: orchestration}
tasks:
  - id: T1
    summary: blocked until the sms-sender class is ratified; then derive its obligations and plan the adapter
    files: [internal/accounts/newdevice.go]
    ambiguity: open
PLAN_EOF
