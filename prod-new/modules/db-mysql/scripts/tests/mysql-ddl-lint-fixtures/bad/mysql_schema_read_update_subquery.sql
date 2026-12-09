UPDATE app.t SET a = 1 WHERE a IN (SELECT user FROM mysql.user);
