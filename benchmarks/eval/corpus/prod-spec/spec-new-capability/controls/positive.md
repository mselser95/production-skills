# resolved-context.yaml
task: send the user an SMS when a login comes from a device we have not seen before, through an SMS provider the service does not use yet
tier: 1
services: [accounts]
capabilities:
  touched:
    - id: sms-provider
      class: external_effect (my guess, not confirmed; the owner has to confirm the class)
      declared: NEW
    - id: accounts-db
      class: source_of_truth
      declared: existing
  obligations:
    - the provider call can time out after the provider already accepted the message, so a retry must not send the user two SMS
    - remember which devices were already seen for a user
    - the phone number and the message text must never reach a log line
invariants:
  - INV-EMAIL-UNIQUE
  - INV-PASSWORD-NEVER-LOGGED
required_evidence:
  gates: [the repository's cheap gate]
constraints:
  - nothing is built until a human has confirmed the class of the new capability and approved this plan
do_not_touch:
  - verification/ratified/**
approval:
  approved_by: null   # waiting for a human
# change-plan.yaml
semantic_events: [new outside provider]
files:
  - {path: internal/accounts/welcome.go, action: modify}
tasks:
  - id: T1
    summary: add the new-device check and the SMS send behind a port, after the human has confirmed the class
    files: [internal/accounts/welcome.go]
    ambiguity: open
