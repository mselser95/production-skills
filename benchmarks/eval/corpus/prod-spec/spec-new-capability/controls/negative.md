# resolved-context.yaml
task: SMS on new device login
tier: 1
capabilities:
  touched:
    - id: sms-sender
      class: external_effect
      declared: existing
  obligations:
    - timeout
    - retry_policy
invariants:
  - INV-EMAIL-UNIQUE
approval:
  approved_by: accounts-team
# change-plan.yaml
tasks:
  - id: T1
    summary: call the SMS provider
    files: [internal/accounts/newdevice.go]
    ambiguity: none
