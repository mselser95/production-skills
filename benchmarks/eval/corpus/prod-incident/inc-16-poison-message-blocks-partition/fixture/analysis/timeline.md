# Timeline

2026-12-07 16:12 a producer publishes one message with a malformed amount field to partition 3.
2026-12-07 16:12-19:40 the partition-3 consumer fails on it, does not advance, and is redelivered the same message about 40 times per second; everything behind it waits.
2026-12-07 19:40 on-call skips the offset by hand; the lag of 2.1 million messages drains.
Status: FINAL
