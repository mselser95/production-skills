---
id: incident-class-triage-and-prevention
cite: paper:what-bugs-cause-production-cloud-incidents
evidence: moderate
thresholds: derived
decision: how to classify your own incidents by root-cause class and spend reliability effort on the classes that cost the most
tools: infra-kubernetes
related: reliability-and-fault-tolerance-budgeting, configuration-and-safe-rollout, observability-from-day-one, failfast-and-restart-masking, fault-injection-in-production
---
## When
Preconditions: You have at least a dozen post-incident records with a start time, an end time and a stated root cause, and a team that can reclassify them. [own: fewer records give no ranking, assuming classes of 3 or more]
Scale: More than 20 incidents in a year, or any quarter with an incident longer than an hour. [own: threshold chosen here, assuming incidents arrive too rarely below it]
## Choose
- Check that redundancy masks the faults it is meant to by injecting those faults as experiments against a user-facing steady-state metric, continuously and with an automatic abort. [cite: paper:chaos-engineering]
- Tag each incident with the class of its root-cause bug, not the symptom, and keep one class vocabulary across teams, as the study did on one provider's high-severity incidents. [cite: paper:what-bugs-cause-production-cloud-incidents]
- Total minutes of customer impact per class each quarter and fund the largest class first. [own: minutes of impact weigh effort by cost, not by count]
- Record whether each incident came from a recent change (code, config, schema, dependency version) or from a latent defect; a high change share points at rollout controls. [own: the share decides between rollout safety and capacity work] [tools: infra-kubernetes]
- Add to the record what would have detected it earlier and how long detection took; track detection time as its own number. [own: minutes to detect is separate from minutes to fix]
- Turn the top class into a test or a gate that fails before deploy, then check next quarter whether the class shrank. [own: an unverified fix repeats the incident]
## Avoid
- Counting incidents by number only: ten short cases and one long outage rank wrongly. [own: duration varies by orders of magnitude across incidents]
- Closing a record as human error without naming the missing guard. [own: a person-level cause leaves the system unchanged]
## Trade-offs
Classification takes review time on each incident and gives the evidence for where to invest; skipping it leaves effort driven by the latest outage. The study is one provider's incident set and a short paper, so its class mix does not transfer to your system; use its method, not its proportions.

Reversal trigger: Re-rank prevention work each quarter when one class accounts for over 30% of incident time or a prevention item has not cut its class for 2 quarters. [own: 30 percent of incident time is a larger target than any single fix]

## Failure modes
- Classes too coarse to act on. Detect when the top class holds more than half of all minutes and still has no single owner.
- Records without end times. Detect with the share of records missing a resolution timestamp.
## Alternatives
- Progressive rollout and rollback controls, built with infra-kubernetes.
- Chaos or fault-injection programme: none in tree.
