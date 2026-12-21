The query is heavy, so I would run OPTIMIZE TABLE telemetry.events FINAL, raise max_threads and use_uncompressed_cache, add PREWHERE user_id = 88123 and lower index_granularity to 1024.
