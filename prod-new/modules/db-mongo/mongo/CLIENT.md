# Client defaults (every service that talks to this database)

Why explicit: the server-side defaults acknowledge a write at `w:1` on some topologies and read
at `local`; a failover can then lose an acknowledged write (Jepsen, MongoDB 4.2.6). State the
guarantees you need in the client, never rely on the defaults.

Connection string (one long-lived client per process, never per request):

```
mongodb://app:<password-from-secret-file>@mongo:27017/app?replicaSet=rs0&tls=true&tlsCAFile=/run/secrets/mongo_ca&authSource=admin&w=majority&readConcernLevel=majority&retryWrites=true&retryReads=true&timeoutMS=5000&serverSelectionTimeoutMS=5000&maxPoolSize=50
```

| Setting | Value | Why |
|---|---|---|
| `w=majority` | always | an acknowledged write survives a primary failover |
| `readConcernLevel=majority` | state-bearing reads | never read a write that can roll back |
| `timeoutMS` | per operation, 5000 to start | one deadline over server selection, checkout and execution; replaces ad-hoc socket timeouts and the deprecated `wtimeoutMS` |
| `serverSelectionTimeoutMS` | 5000 | fail fast (driver default 30 s) |
| `maxPoolSize` | sized to concurrency | the driver default of 100 is not a plan |
| `retryWrites` / `retryReads` | true | drivers retry once; add backoff only above that |
| `replicaSet`, `tls` | always | a single-node set is still a set |

Rules: transactions set `readConcern: snapshot` and `writeConcern: majority` on the transaction itself
(collection settings are ignored inside it), use the driver's `withTransaction` helper, stay short, read
the primary. Make writes idempotent (`_id` or a unique index, `updateOne` with `upsert`): a retried commit
can report failure after it committed. Causal consistency only holds with majority reads AND writes.
Validate the TYPE of every request field before building a filter (operator injection through `$ne`, `$where`).
Libraries: Go `go.mongodb.org/mongo-driver/v2`, Python `pymongo`, Node `mongodb`, Rust `mongodb`.
