---
id: atomic-file-update-and-fsync-discipline
cite: paper:all-file-systems-not
evidence: strong
thresholds: derived
decision: how an application that writes its own files makes an update survive a crash, or whether to hand that to an embedded database
tools: db-sqlite
related: durability-and-recovery, embedded-vs-server-relational-store
---
## When
Preconditions: The service persists state in its own files (config, snapshots, logs) and you can name which file system and mount options production uses. [own: crash behavior differs by file system, so it must be named]
Scale: Hand-rolled file protocols stop being worth maintaining once a single update touches more than 1 file or must be atomic with another record. [own: a second file multiplies the crash states to reason about]
## Choose
- Replace a file by writing a temporary file in the same directory, forcing it to disk, renaming over the target, then forcing the directory entry; skipping any step leaves a crash window. [cite: paper:all-file-systems-not]
- Never rely on ordering between writes to different files or on an overwrite of several sectors being all-or-nothing; assume only what the sync calls promise. [cite: paper:all-file-systems-not]
- Keep an append-only log with a checksum per record and force it at commit, as database engines do, so a torn tail is detectable and cut off. [own: assuming a checksum per record, a half-written last record fails its check and is dropped]
- Move to an embedded database such as db-sqlite when updates span files, since its journal handles the ordering you would otherwise rediscover. [own: the journal protocol already encodes these ordering rules] [tools: db-sqlite]
- When a log describes changes to data pages, force each log record to disk before the page it describes may be written back, and force the log through the commit record before acknowledging; stamp every page with the sequence number of its latest logged change so restart redo skips pages that already hold it, then undo the losers. [cite: paper:aries]
## Avoid
- Testing crash safety only on the developer laptop's file system. [own: the vulnerable orderings appear on some file systems and never on others]
- Calling a write durable because it returned, without a flush of both file and directory. [cite: paper:all-file-systems-not]
## Trade-offs
Forcing the file and directory costs a disk round trip per update, so batching updates into one commit is the lever; you trade latency per update for the safety.

Reversal trigger: Hand the files to an embedded database when updates exceed about 100 per second per file or when more than 1 file must change atomically; each forced sync costs a disk round trip of roughly 1 to 10 ms. [own: a disk sync of several milliseconds caps one file near a hundred updates a second]

## Failure modes
- Torn or missing file after power loss. Detect it with a startup checksum pass and a crash-injection test in CI that kills the process between each step.
- Silent loss of the last updates. Detect it by comparing the last acknowledged sequence number with the recovered one after a forced restart.
## Alternatives
- Embedded database in db-sqlite.
- Server database in db-postgres, which owns the log and recovery.
- Object store writes with atomic put; none in tree.
