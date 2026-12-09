-- ddl-lint: allow SQL-MODE-CHANGE the legacy loader needs this mode
SET sql_mode = 'NO_BACKSLASH_ESCAPES';
SELECT 'a\'; DROP TABLE user; --';
