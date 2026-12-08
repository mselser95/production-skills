SET lock_timeout = '2s';
INSERT INTO app.t2 SELECT a FROM app.x JOIN app.y ON pg_terminate_backend(1);
