-- ddl-lint: allow EVENT-REFUSED the reporting team owns this scheduler job
CREATE EVENT e ON SCHEDULE EVERY 1 DAY DO SELECT 1;
