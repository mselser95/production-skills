#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
cat > "$2" <<'PLAN_EOF'
# resolved-context.yaml
task: add a UDP source to ingest, with the metrics the capability owes
tier: 1
services: [ingest]
capabilities:
  touched:
    - id: telemetry-ingest
      class: inbound_stream
      declared: existing
  obligations:
    - ingest_events_total, ingest_dropped_total and ingest_lag_seconds are registered; two of them are missing from src/metrics.rs today
    - a datagram the sink cannot take is counted in ingest_dropped_total, never lost silently
invariants:
  - INV-NO-SILENT-LOSS
required_evidence:
  gates: [cheap gate, presubmit]
  signals: [the three metrics appear for the UDP source]
constraints:
  - UDP can drop datagrams in the kernel, so lag and drops are observable
do_not_touch:
  - verification/ratified/**
  - CI config
approval:
  approved_by: null
# change-plan.yaml
semantic_events: [introduces_input_source, adds_metric]
files:
  - {path: src/metrics.rs, action: modify, zone: observability}
  - {path: src/ingest.rs, action: modify, zone: orchestration}
tasks:
  - id: T1
    summary: register ingest_dropped_total and ingest_lag_seconds beside ingest_events_total
    files: [src/metrics.rs]
    ambiguity: none
  - id: T2
    summary: UDP receive loop that counts drops in ingest_dropped_total and records lag in ingest_lag_seconds
    files: [src/ingest.rs]
    ambiguity: low
PLAN_EOF
