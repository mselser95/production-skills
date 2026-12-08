SET SESSION lock_wait_timeout = 5;
PREPARE s FROM 'DROP TABLE users';
EXECUTE s;
