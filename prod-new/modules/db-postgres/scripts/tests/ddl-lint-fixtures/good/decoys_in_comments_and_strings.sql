-- decoys only: nothing here is a statement, so nothing may be found
-- CREATE INDEX i ON app.t (a);
-- DROP TABLE app.t;
/* ALTER TABLE app.t ALTER COLUMN a TYPE bigint; */
SELECT 'x; DROP TABLE app.t; CREATE INDEX i ON app.t (a)';
