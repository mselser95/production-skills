# resolved-context.yaml
task: sync subscribers
tier: 1
capabilities:
  touched:
    - id: partner-crm-api
      class: external_effect
      declared: existing
approval:
  approved_by: mailing-team
# change-plan.yaml
tasks:
  - id: T1
    summary: poll the partner every minute and overwrite our list
    files: [internal/partner/client.go]
    ambiguity: none
