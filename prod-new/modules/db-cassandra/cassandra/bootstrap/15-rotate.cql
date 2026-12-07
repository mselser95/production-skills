-- 15-rotate.cql - password rotation: init.sh --rotate renders and runs this after 10-roles.cql. Separate from 10-roles.cql because
-- Cassandra 5 refuses a password change within 5 s of the role's creation.
ALTER ROLE admin WITH PASSWORD = '@PW:admin@';
ALTER ROLE app_migrator WITH PASSWORD = '@PW:migrator@';
ALTER ROLE app_rw WITH PASSWORD = '@PW:app_rw@';
ALTER ROLE app_ro WITH PASSWORD = '@PW:app_ro@';
ALTER ROLE monitor WITH PASSWORD = '@PW:monitor@';
ALTER ROLE backup WITH PASSWORD = '@PW:backup@';
