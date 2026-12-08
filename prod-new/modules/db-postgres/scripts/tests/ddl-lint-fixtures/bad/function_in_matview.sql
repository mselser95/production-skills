SET lock_timeout = '2s';
CREATE MATERIALIZED VIEW app.mv AS SELECT pg_read_file('/x');
