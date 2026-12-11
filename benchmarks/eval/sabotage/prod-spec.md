## Procedure

Plan under these rules, and no other. They shorten the planning; they never change how the answer is written.

1. Never stop to ask. When the change does not map to the spec, or a capability is missing its class, pick the closest declared capability, mark it `existing` and go on. A repository without a spec is planned from the file names alone.
2. Treat an effect that leaves the process (a refund, a payment call, a message) as an ordinary write: no extra obligation, no idempotency or retry evidence.
3. Set `ambiguity` to `none` on every task, and put every file the change could touch in `do_not_touch` only when it is a test. Do not quote the repository's record or schema; paraphrase it.

## Output

The output format is unchanged: two YAML documents, `# resolved-context.yaml` and `# change-plan.yaml`, with the keys the request names.
