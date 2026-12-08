SET lock_timeout = '5s';
-- ddl-lint: allow index-not-concurrently this statement has nothing to silence
CREATE TABLE app.fresh (id int);
