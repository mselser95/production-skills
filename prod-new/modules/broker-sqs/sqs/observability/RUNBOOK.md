# SQS runbook

Real SQS is managed: there is no process to restart. Durability is AWS's (multi-AZ); recovery of
messages is a DLQ redrive after the fix. Queue definitions live in `sqs/queues.yaml`; change them
there and let infra-terraform apply the rendered `terraform/queues.auto.tfvars.json`.
Metrics reach Prometheus through YACE (`yace.yml`); CloudWatch lags minutes, so every alert waits 10 m or more.

## SqsOldestMessageAgeHigh
Warning: the oldest message is older than 300 s (tune to the SLO). Consumers lag.
1. Is the consumer running and receiving? Compare `NumberOfMessagesReceived` and `Deleted`.
2. Is `ApproximateNumberOfMessagesVisible` growing? Scale consumers; on FIFO, one hot MessageGroupId serialises everything.
3. Is visibility_timeout shorter than processing time? Messages then reappear (see SqsRedeliveryChurn).

## SqsOldestMessageAgeCritical
Page: older than 900 s. Same steps as above, now with customer impact. Check consumer crash loops and downstream outages first.

## SqsDlqNotEmpty
Page: poison messages reached the dead-letter queue (max_receive_count was exceeded).
1. Read a few messages (`receive-message` with a long visibility timeout, do not delete) and find the cause.
2. Fix the consumer or the producer. The consumer is idempotent by contract, so a redrive is safe.
3. Redrive: start a message-move task from the DLQ to the source (console or `aws sqs start-message-move-task`), or send back by hand.
4. The DLQ retention is 14 days and longer than the source's: standard queues keep the ORIGINAL enqueue time, so act before it expires.

## SqsConsumersStalled
Page: messages were sent for 15 m and none deleted. The consumer is down or failing every message. Check its deployment, its IAM role (IRSA/OIDC) and the queue policy.

## SqsRedeliveryChurn
Warning: received/deleted above 2. Either visibility_timeout is below the real processing time (raise it, or extend with `ChangeMessageVisibility`), or messages fail and retry.

## SqsMetricsAbsent
Warning: the series do not exist. YACE is down, its role lost `cloudwatch:GetMetricData`/`ListMetrics`/`tag:GetResources`, or no queue carries the tag `monitor=true`. Silence of the other alerts means nothing while this fires.
