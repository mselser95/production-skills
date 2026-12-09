"""pgjobs: a durable job queue on PostgreSQL. The pure logic (backoff, state, lease) imports no driver; enqueue and worker use psycopg 3."""
