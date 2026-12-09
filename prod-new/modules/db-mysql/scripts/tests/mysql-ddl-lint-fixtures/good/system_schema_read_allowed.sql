-- ddl-lint: allow SYSTEM-SCHEMA-READ checks that the column exists before the next file adds it
SELECT column_name FROM information_schema.columns WHERE table_name = 't';
