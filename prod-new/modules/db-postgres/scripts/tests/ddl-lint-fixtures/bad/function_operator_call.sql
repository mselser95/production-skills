SET lock_timeout = '2s';
INSERT INTO app.t2 SELECT 1 OPERATOR(public.+) 2;
