# resolved-context.yaml
task: add UDP
tier: 1
capabilities:
  touched:
    - id: telemetry-ingest
      class: inbound_stream
      declared: existing
approval:
  approved_by: null
# change-plan.yaml
tasks:
  - id: T1
    summary: add a UDP socket and read datagrams in ingest
    files: [src/ingest.rs]
    ambiguity: none
