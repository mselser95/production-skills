-- 20-hardening.sql - run as SYS in the PDB after 10-roles.sql. Idempotent.
-- (1) PUBLIC may not execute the packages that reach the file system, the network or other languages. A REVOKE from PUBLIC inside a
--     PDB changes that PDB only. Kept on purpose, with the reason the live script PROVES (an app role is refused where it matters):
--     DBMS_LOB (BFILE needs a directory grant), DBMS_SQL/DBMS_SESSION/DBMS_UTILITY/DBMS_STATS/
--     DBMS_XPLAN/DBMS_METADATA/DBMS_RANDOM/UTL_ENCODE/UTL_URL/DBMS_XMLGEN (pure computation or the caller's own objects).
whenever sqlerror exit failure rollback
set define off verify off feedback off
VARIABLE inv_before NUMBER
-- Oracle-maintained components (Text, Spatial, sharding...) lean on PUBLIC grants: after the revokes some of THEIR objects stay INVALID even after a serial recompile (observed on
-- the pinned image: CTXSYS.TEXTOPTSTATS, MDSYS.SDO_PC_PKG, GSMADMIN_INTERNAL.DBMS_GSM_*; oracle-live.sh prints the count). The module uses none of them, so the comparison is about the
-- schemas that are NOT Oracle-maintained (this module's and the application's): they must not get worse.
BEGIN SELECT COUNT(*) INTO :inv_before FROM dba_objects o WHERE o.status = 'INVALID' AND o.owner IN (SELECT username FROM dba_users WHERE oracle_maintained = 'N'); END;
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
-- an object that depended on a revoked package turns INVALID: fail if more objects are invalid than before the revokes (no recompile here: utlrp is the operator's call)
-- (the revokes invalidated Oracle-owned objects that depended on the PUBLIC grants: 432 on the pinned image, observed). Recompile serially (parallel recompilation is a
-- parallel feature, not in Free) and fail if MORE objects are invalid than before the revokes: those would be objects that really needed the PUBLIC grant.
BEGIN UTL_RECOMP.RECOMP_SERIAL(); END;
/
DECLARE v_after NUMBER; v_names VARCHAR2(400);
BEGIN
  SELECT COUNT(*) INTO v_after FROM dba_objects o WHERE o.status = 'INVALID' AND o.owner IN (SELECT username FROM dba_users WHERE oracle_maintained = 'N');
  IF v_after > :inv_before THEN
    SELECT LISTAGG(owner || '.' || object_name, ',') WITHIN GROUP (ORDER BY owner, object_name) INTO v_names FROM (SELECT owner, object_name FROM dba_objects WHERE status = 'INVALID' AND owner IN (SELECT username FROM dba_users WHERE oracle_maintained = 'N') ORDER BY owner, object_name FETCH FIRST 8 ROWS ONLY);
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

-- (3) The monitor reads ONE number from the audit trail through a narrow SYS-owned view (the base trail holds statements and user names and is NOT granted).
--     An older bootstrap granted the base trail directly: that grant is revoked (ORA-01927/-942 mean it was never there).
CREATE OR REPLACE VIEW sys.app_failed_logons_5m AS
  SELECT COUNT(*) AS failed_5m FROM audsys.unified_audit_trail
   WHERE action_name = 'LOGON' AND return_code <> 0 AND event_timestamp > SYSTIMESTAMP - INTERVAL '5' MINUTE;
GRANT SELECT ON sys.app_failed_logons_5m TO ora_monitor;
BEGIN
  EXECUTE IMMEDIATE 'REVOKE SELECT ON audsys.unified_audit_trail FROM ora_monitor';
EXCEPTION WHEN OTHERS THEN IF SQLCODE NOT IN (-1927, -942) THEN RAISE; END IF;
END;
/

-- (4) The image gives PDBADMIN (PDB_DBA) and SYSTEM (DBA) the SAME password as SYS and they accept TCP logins: lock both here (SYSTEM in the root: init.sh).
ALTER USER pdbadmin ACCOUNT LOCK;
ALTER USER system ACCOUNT LOCK;
exit 0
