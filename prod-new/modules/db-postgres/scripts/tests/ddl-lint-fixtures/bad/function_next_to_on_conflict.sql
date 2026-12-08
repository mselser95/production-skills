SET lock_timeout = '2s';
INSERT INTO app.t2 (id, a) VALUES (1, 2) ON CONFLICT (id) DO UPDATE SET a = evilfn();
