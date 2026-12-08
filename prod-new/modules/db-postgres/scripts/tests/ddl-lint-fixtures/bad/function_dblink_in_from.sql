SET lock_timeout = '2s';
INSERT INTO app.t2 SELECT * FROM dblink('x', 'y') AS r(a int);
