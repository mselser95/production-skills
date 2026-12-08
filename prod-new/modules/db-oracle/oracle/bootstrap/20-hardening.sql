-- 20-hardening.sql - run as SYS in the PDB after 10-roles.sql. Idempotent.
-- (1) PUBLIC may not execute the packages that reach the file system, the network or other languages. A REVOKE from PUBLIC inside a
--     PDB changes that PDB only. Kept on purpose, with the reason the live script PROVES (an app role is refused where it matters):
--     DBMS_LOB (BFILE needs a directory grant), DBMS_SQL/DBMS_SESSION/DBMS_UTILITY/DBMS_STATS/
--     DBMS_XPLAN/DBMS_METADATA/DBMS_RANDOM/UTL_ENCODE/UTL_URL/DBMS_XMLGEN (pure computation or the caller's own objects).
whenever sqlerror exit failure rollback
set define off verify off feedback off
-- REVOKE is not idempotent (ORA-01927 on the second run, observed): the block ignores exactly that code.
BEGIN
  FOR r IN (SELECT column_value AS n FROM TABLE(sys.odcivarchar2list('UTL_TCP','UTL_HTTP','UTL_SMTP','UTL_INADDR','UTL_FILE','HTTPURITYPE','DBMS_LDAP','DBMS_JAVA','DBMS_JOB','DBMS_ADVISOR','DBMS_SCHEDULER'))) LOOP   -- free-only: DBMS_ADVISOR is revoked from PUBLIC here, not used
    BEGIN
      EXECUTE IMMEDIATE 'REVOKE EXECUTE ON sys.' || r.n || ' FROM PUBLIC';
    EXCEPTION WHEN OTHERS THEN IF SQLCODE != -1927 THEN RAISE; END IF;
    END;
  END LOOP;
END;
/

-- (2) Unified auditing is on in this image (v$option 'Unified Auditing' = TRUE; a core feature, no option licence). Two policies: failed
--     logons, and every account / role / privilege change plus DDL on tables. Policies are created once and enabled; a second run is a no-op.
BEGIN
  EXECUTE IMMEDIATE 'CREATE AUDIT POLICY app_logon_failed ACTIONS LOGON';
EXCEPTION WHEN OTHERS THEN IF SQLCODE != -46358 THEN RAISE; END IF;   -- ORA-46358: policy already exists
END;
/
BEGIN
  EXECUTE IMMEDIATE 'CREATE AUDIT POLICY app_account_ddl ACTIONS CREATE USER, ALTER USER, DROP USER, CREATE ROLE, ALTER ROLE, DROP ROLE, GRANT, REVOKE, CREATE TABLE, ALTER TABLE, DROP TABLE, TRUNCATE TABLE, CREATE PROFILE, ALTER PROFILE, DROP PROFILE';
EXCEPTION WHEN OTHERS THEN IF SQLCODE != -46358 THEN RAISE; END IF;
END;
/
AUDIT POLICY app_logon_failed WHENEVER NOT SUCCESSFUL;
AUDIT POLICY app_account_ddl;
exit 0
