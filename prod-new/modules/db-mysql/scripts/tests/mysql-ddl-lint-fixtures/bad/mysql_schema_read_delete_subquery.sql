DELETE FROM app.t WHERE a IN (SELECT user FROM mysql.user);
