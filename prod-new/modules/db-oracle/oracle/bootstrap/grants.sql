-- grants.sql - run by migrate.sh as app_migrator after the migrations, and by init.sh. Oracle has no default privileges: every new table
-- needs its grant, so this converges the two app roles on whatever tables the schema holds. The roles, not the accounts, carry the grants.
-- Sequences are not granted: an identity column is served through the table privilege.
whenever sqlerror exit failure rollback
set define off verify off feedback off
BEGIN
  FOR t IN (SELECT table_name FROM user_tables WHERE table_name NOT LIKE 'ISEQ$$%' AND table_name NOT LIKE 'DR$%') LOOP
    EXECUTE IMMEDIATE 'GRANT SELECT, INSERT, UPDATE, DELETE ON "' || t.table_name || '" TO app_rw_role';
    EXECUTE IMMEDIATE 'GRANT SELECT ON "' || t.table_name || '" TO app_ro_role';
  END LOOP;
END;
/
exit 0
