---
id: configuration-and-safe-rollout
cite: paper:holistic-configuration-management-facebook
evidence: moderate
thresholds: derived
decision: how to review, validate and roll out configuration changes, and when to use a flag or kill switch instead of a deploy
tools: infra-kubernetes, infra-terraform, infra-ansible
related: infrastructure-as-code-boundaries, deployment-substrate-choice, declarative-reconciliation-controllers, incident-class-triage-and-prevention, reliability-and-fault-tolerance-budgeting, cell-based-blast-radius, operations-friendly-service-design
---
## When
Preconditions: Behaviour of a running service can be changed by configuration, flags or infrastructure settings that ship separately from code, and a bad value can reach all instances quickly. Check it by listing which settings change without a code deploy and how long a bad value takes to reach every instance.
Scale: Any setting that reaches more than one instance within minutes needs the same staged path as code. [own: blast radius depends on propagation speed, not on the size of the diff] Numeric bar: reach of more than 1 instance. [own: more than one instance is by definition a fleet change]
## Choose
- Treat configuration as code: it lives in version control, goes through review, and is validated by a schema or type check before it can be applied. [cite: paper:holistic-configuration-management-facebook]
- Roll out changes in stages, a small canary first and wider only after health signals hold, with an automatic stop on regression (an orchestrator rollout itself stops only on readiness, so health-signal gating needs your own check). [cite: paper:holistic-configuration-management-facebook]
- Check values against ranges and dependencies, not only syntax; many production configuration errors are legal-looking wrong values. [cite: paper:empirical-study-configuration-errors]
- Test the error and misconfiguration paths: a large share of the worst failures come from handling of errors that was never exercised. [cite: paper:simple-testing-can-prevent]
- Expect configuration and deployment to be a leading class of incident cause, and give them the same review depth as application code. [cite: paper:holistic-configuration-management-facebook]
- Use a feature flag to separate release from exposure, and a kill switch for a risky path that can be turned off in seconds without a deploy. Give every flag an owner and a removal date. [own: stale flags become untested code paths]
- Keep rollback one step: the previous known-good configuration stays addressable, and an orchestrator rollout halts itself when new instances do not become ready. [own: rollback speed bounds incident duration] [tools: infra-kubernetes]
```yaml
# fragment of a Deployment
kind: Deployment
spec:
  minReadySeconds: 30
  progressDeadlineSeconds: 300
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 0
      maxSurge: 1
  template:
    metadata:
      annotations:
        config-checksum: "3f9a1c"
    spec:
      volumes:
        - name: cfg
          configMap:
            name: app-config-v42
---
kind: ConfigMap
metadata:
  name: app-config-v42
immutable: true
```
## Avoid
- Editing live configuration by hand on a host or in a console, which skips review and leaves drift. [own: unreviewed edits are the typical source of unexplained changes] [tools: infra-terraform, infra-ansible]
- Pushing one change to all instances at once because it is only a value. [cite: paper:holistic-configuration-management-facebook]
- Flags that interact without a documented default, since combinations are never all tested. [own: combinatorial states exceed the test matrix]
- Letting a missing or unparsable value fall back silently to a default. [cite: paper:empirical-study-configuration-errors]
## Trade-offs
Staged rollout slows a change in exchange for a bounded blast radius. Flags add runtime branches and cleanup debt; kill switches add a control path that must itself be reliable. A zero-unavailable rolling update needs spare capacity during the surge.
Reverse to a faster path only for a change that is itself the fix for an active incident, and keep the validation step even then. [own: speed is acceptable only with the check retained]

Reversal trigger: Drop a flag once it has served 100% of traffic for 30 days; add a staged path when a setting reaches more than 1 instance, in steps of 1%, 10%, 100% with a 10 minute bake. [own: a month at full traffic means the flag is permanent behaviour]

## Failure modes
- A bad value reaches all instances before a signal appears. Detect with error rate and latency compared between canary and baseline during rollout.
- Rollout stalls with old and new pods mixed. Detect with the deployment condition for exceeded progress deadline and ready replica counts.
- Drift between declared and live settings. Detect with a scheduled plan or diff that must be empty.
- Stale flags. Detect with a count of flags past their removal date.
- Edited in place ConfigMap bypasses the rollout: running pods see the change unevenly or not at all. Detect by comparing the config checksum annotation across pods. Prefer versioned immutable ConfigMaps (immutable: true, name with version suffix) referenced from the pod template.
## Alternatives
- Orchestrator rolling update, built with infra-kubernetes: wins for application and per-service settings.
- Declarative infrastructure change, built with infra-terraform: wins for cloud resources, with plan review as the gate.
- Host configuration push, built with infra-ansible: wins only for machines you manage directly.
- Dedicated flag or config service, none in tree: wins when many services need per-request targeting.
