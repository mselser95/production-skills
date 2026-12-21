# Timeline

2026-11-14 09:02 the orders downstream starts answering 503 for one shard.
2026-11-14 09:03 every failed call is retried at once by the client; load on the downstream grows about 4x within two minutes and the 503s spread to healthy shards.
2026-11-14 09:21 operators shed traffic by hand; recovery 09:40.
Status: FINAL
