SET lock_timeout = '2s';
INSERT INTO app.t2 SELECT b LIKE ('x%'), sum(a) OVER (PARTITION BY evilfn(c)) FROM app.t;
