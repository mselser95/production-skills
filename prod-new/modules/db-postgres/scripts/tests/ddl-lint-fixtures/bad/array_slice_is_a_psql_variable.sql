SET lock_timeout = '2s';
UPDATE app.t SET a = b[1:2] WHERE id = 1;
