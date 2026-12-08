SET lock_timeout = '2s';
INSERT INTO app.t2 VALUES (pg_terminate_backend(1));
