SET lock_timeout = '2s';
INSERT INTO app.t2 SELECT conflict(1), cube(2), over(3), like('x'), rollup(4);
