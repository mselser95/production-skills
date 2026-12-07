-- +goose Up
SET lock_timeout = '5s';
CREATE TABLE app.t (id bigint PRIMARY KEY, name text NOT NULL);
ALTER TABLE app.t ADD COLUMN extra text NOT NULL;
ALTER TABLE app.t ADD CONSTRAINT t_chk CHECK (id > 0);
CREATE INDEX t_name ON app.t (name);
ALTER TABLE app.t ADD CONSTRAINT t_name_key UNIQUE (name);
ALTER TABLE app.t ALTER COLUMN name SET NOT NULL;
-- +goose Down
DROP TABLE app.t;
