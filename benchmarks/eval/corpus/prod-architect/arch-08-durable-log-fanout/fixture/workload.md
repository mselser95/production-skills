# Trade event backbone

- 25,000 events per second sustained from the matching engine, about 300 bytes each.
- Six independent consumer teams read every event: risk, ledger, notifications, analytics, audit, surveillance. They fall behind at different times.
- Events for one account must be processed in order; different accounts are independent.
- Any consumer must be able to replay the last 7 days from the start after a bug; auditors need the same events again.
- Team: 14 engineers including a platform team that already runs stateful clusters.
- The existing PostgreSQL holds balances only; it is not used for events.
