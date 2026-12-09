SET lock_timeout = '2s';
CREATE TABLE app.z AS SELECT pg_read_file('/x');
