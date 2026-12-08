SET lock_timeout = '2s';
INSERT INTO app.t2 SELECT CURRENT_TIMESTAMP(3), evilfn();
