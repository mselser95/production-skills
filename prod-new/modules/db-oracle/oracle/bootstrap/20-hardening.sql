-- 20-hardening.sql - run as SYS in the PDB after 10-roles.sql. Idempotent.
-- (1) PUBLIC may not execute the packages that reach the file system, the network or other languages. A REVOKE from PUBLIC inside a
--     PDB changes that PDB only. Kept on purpose, with the reason the live script PROVES (an app role is refused where it matters):
--     DBMS_LOB (BFILE needs a directory grant), DBMS_SQL/DBMS_SESSION/DBMS_UTILITY/DBMS_STATS/
--     DBMS_XPLAN/DBMS_METADATA/DBMS_RANDOM/UTL_ENCODE/UTL_URL/DBMS_XMLGEN (pure computation or the caller's own objects).
whenever sqlerror exit failure rollback
set define off verify off feedback off
VARIABLE inv_before NUMBER
BEGIN SELECT COUNT(*) INTO :inv_before FROM dba_objects WHERE status = 'INVALID'; END;
/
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

-- The revokes invalidate Oracle-owned objects that depended on the PUBLIC grants (432 on the pinned image; most revalidate). The 7 that do not are in Text (CTXSYS), Spatial (MDSYS) and
-- global data services (GSMADMIN_INTERNAL); dba_dependencies names what they need (observed: CTXSYS -> HTTPURITYPE; MDSYS -> HTTPURITYPE, UTL_FILE, UTL_HTTP, UTL_TCP; GSMADMIN_INTERNAL ->
-- DBMS_SCHEDULER, UTL_TCP). Those schemas get exactly those EXECUTEs directly (they had them through PUBLIC before): no module account does, and acl-check keeps proving that.
BEGIN
  FOR g IN (SELECT 'CTXSYS' u, 'HTTPURITYPE' o FROM dual UNION ALL SELECT 'MDSYS', 'HTTPURITYPE' FROM dual UNION ALL SELECT 'MDSYS', 'UTL_FILE' FROM dual
            UNION ALL SELECT 'MDSYS', 'UTL_HTTP' FROM dual UNION ALL SELECT 'MDSYS', 'UTL_TCP' FROM dual
            UNION ALL SELECT 'GSMADMIN_INTERNAL', 'DBMS_SCHEDULER' FROM dual UNION ALL SELECT 'GSMADMIN_INTERNAL', 'UTL_TCP' FROM dual) LOOP
    -- the instance's own MMON and AQ slave jobs (init.sh names them) run for a minute after every open and can still deadlock a GRANT on a SYS object (ORA-00060, observed), so it is retried, a bounded
    -- 6 times 3 s, and nothing else is (ORA-01917: that component is not installed)
    FOR i IN 1..6 LOOP
      BEGIN
        EXECUTE IMMEDIATE 'GRANT EXECUTE ON sys.' || g.o || ' TO ' || g.u;
        EXIT;
      EXCEPTION WHEN OTHERS THEN
        IF SQLCODE = -1917 THEN EXIT;
        ELSIF SQLCODE = -60 AND i < 6 THEN DBMS_SESSION.SLEEP(3);
        ELSE RAISE;
        END IF;
      END;
    END LOOP;
  END LOOP;
END;
/
-- Re-read after the revokes: ORA-01927 above only means "PUBLIC did not hold it", so verify that NONE of the targeted grants remains, and that the revokes did not
-- leave more invalid objects than before (an object depending on a revoked package turns INVALID).
DECLARE v_left NUMBER; v_list VARCHAR2(500);
BEGIN
  SELECT COUNT(*), LISTAGG(table_name, ',') WITHIN GROUP (ORDER BY table_name) INTO v_left, v_list FROM dba_tab_privs
   WHERE grantee = 'PUBLIC' AND privilege = 'EXECUTE' AND owner = 'SYS'
     AND table_name IN ('UTL_TCP','UTL_HTTP','UTL_SMTP','UTL_INADDR','UTL_FILE','HTTPURITYPE','DBMS_LDAP','DBMS_JAVA','DBMS_JOB','DBMS_ADVISOR','DBMS_SCHEDULER');
  IF v_left > 0 THEN RAISE_APPLICATION_ERROR(-20010, 'PUBLIC still holds EXECUTE on: ' || v_list); END IF;
END;
/
-- recompile serially (parallel recompilation is not in Free), then require NO MORE invalid objects than before the revokes (any owner)
BEGIN
  FOR i IN 1..6 LOOP
    BEGIN
      UTL_RECOMP.RECOMP_SERIAL();
      EXIT;
    EXCEPTION WHEN OTHERS THEN
      IF SQLCODE = -60 AND i < 6 THEN DBMS_SESSION.SLEEP(3); ELSE RAISE; END IF;
    END;
  END LOOP;
END;
/
DECLARE v_after NUMBER; v_names VARCHAR2(400);
BEGIN
  SELECT COUNT(*) INTO v_after FROM dba_objects o WHERE o.status = 'INVALID';
  IF v_after > :inv_before THEN
    SELECT LISTAGG(owner || '.' || object_name, ',') WITHIN GROUP (ORDER BY owner, object_name) INTO v_names FROM (SELECT owner, object_name FROM dba_objects WHERE status = 'INVALID' ORDER BY owner, object_name FETCH FIRST 8 ROWS ONLY);
    RAISE_APPLICATION_ERROR(-20011, 'the PUBLIC revokes left ' || (v_after - :inv_before) || ' more invalid object(s) than before (first: ' || v_names || ')');
  END IF;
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

-- (3) The monitor reads two narrow views, never the audit trail or the dictionary. They belong to APP_OBS: a schema nobody can log into (NO AUTHENTICATION, locked) that holds
--     exactly two SELECTs, both WITH GRANT OPTION (without it a view owner cannot let another user read through the view: ORA-41900, observed). They are NOT SYS-owned views.
--     Older bootstraps granted the base trail to the monitor and kept a SYS view: both are removed here (ORA-01927/-942/-1434 mean they were never there).
GRANT SELECT ON audsys.unified_audit_trail TO app_obs WITH GRANT OPTION;
GRANT SELECT ON sys.dba_users TO app_obs WITH GRANT OPTION;
CREATE OR REPLACE VIEW app_obs.failed_logons_5m AS
  SELECT COUNT(*) AS failed_5m FROM audsys.unified_audit_trail
   WHERE action_name = 'LOGON' AND return_code <> 0 AND event_timestamp > SYSTIMESTAMP - INTERVAL '5' MINUTE;
CREATE OR REPLACE VIEW app_obs.account_state AS
  SELECT username, CASE WHEN expiry_date IS NULL THEN 99999 ELSE ROUND(expiry_date - SYSDATE, 1) END AS days_to_expiry, CASE WHEN account_status = 'OPEN' THEN 0 ELSE 1 END AS not_open
    FROM sys.dba_users WHERE username IN ('APP_MIGRATOR', 'APP_LEDGER', 'APP_RW', 'APP_RO', 'ORA_MONITOR');
GRANT SELECT ON app_obs.failed_logons_5m TO ora_monitor;
GRANT SELECT ON app_obs.account_state TO ora_monitor;
BEGIN
  EXECUTE IMMEDIATE 'REVOKE SELECT ON audsys.unified_audit_trail FROM ora_monitor';
EXCEPTION WHEN OTHERS THEN IF SQLCODE NOT IN (-1927, -942) THEN RAISE; END IF;
END;
/
BEGIN
  EXECUTE IMMEDIATE 'DROP VIEW sys.app_failed_logons_5m';
EXCEPTION WHEN OTHERS THEN IF SQLCODE != -942 THEN RAISE; END IF;
END;
/

-- (4) The image gives PDBADMIN (PDB_DBA) and SYSTEM (DBA) the SAME password as SYS and they accept TCP logins: lock both here (SYSTEM in the root: init.sh).
ALTER USER pdbadmin ACCOUNT LOCK;
ALTER USER system ACCOUNT LOCK;
exit 0
