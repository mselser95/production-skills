-- +goose Up
SET lock_timeout = '5s';
DROP TABLE app.old_things;
-- +goose Down
SELECT 1;
