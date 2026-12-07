# Runbook

One entry per alert rule, as a level-two heading whose text is the alert name
exactly. Every alert rule links its entry with the annotation
`runbook: "<path>/RUNBOOK.md#<lowercased-alertname>"`. Copy the block below for
each alert and fill every field; an entry with a placeholder left in it fails
the checker.

## {{AlertName}}

### What fired

{{The expression in words, the threshold, the `for:` duration and the
severity label.}}

### Impact

{{Who or what is affected right now, and what gets worse if nobody acts.}}

### First three checks

1. {{what this tells you}}: `{{exact query or command}}`
2. {{what this tells you}}: `{{exact query or command}}`
3. {{what this tells you}}: `{{exact query or command}}`

### Mitigation

{{Steps that stop the harm, in order, each reversible. Say what NOT to do
first.}}

### Rollback

{{How to undo the most recent change if it is the cause, and how to undo the
mitigation if it made things worse.}}

### Escalation

{{Who to page next, after how many minutes, through which channel.}}

### How to prove it is fixed

{{The query or command and the value that shows recovery, plus how long it
must hold before the incident is closed.}}
