SET lock_timeout = '2s';
INSERT INTO app.t2 SELECT public.now();
