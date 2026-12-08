SET lock_timeout = '2s';
INSERT INTO app.t2 WITH d AS (DELETE FROM app.t RETURNING *) SELECT * FROM d;
