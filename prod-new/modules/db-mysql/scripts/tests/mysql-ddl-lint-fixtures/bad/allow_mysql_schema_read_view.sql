-- ddl-lint: allow SYSTEM-SCHEMA-READ the view is for the support team only
CREATE SQL SECURITY INVOKER VIEW v AS SELECT user FROM mysql.user;
