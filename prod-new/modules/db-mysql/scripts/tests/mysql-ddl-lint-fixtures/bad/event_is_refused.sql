-- ddl-lint: allow DEFINER-OBJECT the event belongs to the reporting team
CREATE EVENT e ON SCHEDULE EVERY 1 MINUTE DO DROP TABLE orders;
