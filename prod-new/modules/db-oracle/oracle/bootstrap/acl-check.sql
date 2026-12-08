-- acl-check.sql - one row per finding, `ACL-FAIL <ACCOUNT>: <what>`, then a final `ACL-DONE accounts=N` row. Read it with acl-check.sh (fail-closed).
-- Privileges are collected through three paths: DIRECT grants, ROLES (recursive closure), and PUBLIC. Run as SYS in the PDB.
set heading off feedback off pagesize 0 linesize 500 trimspool on
WITH accts (username, allowed_sys, allowed_roles) AS (
  SELECT 'APP_MIGRATOR', 'CREATE SESSION,CREATE TABLE,CREATE SEQUENCE,CREATE VIEW', '' FROM dual UNION ALL
  SELECT 'APP_LEDGER',   'CREATE SESSION', ''             FROM dual UNION ALL
  SELECT 'APP_RW',       'CREATE SESSION', 'APP_RW_ROLE'  FROM dual UNION ALL
  SELECT 'APP_RO',       'CREATE SESSION', 'APP_RO_ROLE'  FROM dual UNION ALL
  SELECT 'ORA_MONITOR',  'CREATE SESSION', ''             FROM dual UNION ALL
  SELECT 'APP_META',     '', ''                           FROM dual UNION ALL
  SELECT 'APP_OBS',      '', ''                           FROM dual),
closure (account, role) AS (
  SELECT g.grantee, g.granted_role FROM dba_role_privs g WHERE g.grantee IN (SELECT username FROM accts)
  UNION ALL
  SELECT c.account, g.granted_role FROM closure c JOIN dba_role_privs g ON g.grantee = c.role),
holders (account, holder, via) AS (
  SELECT username, username, 'direct grant' FROM accts
  UNION SELECT account, role, 'role ' || role FROM closure
  UNION SELECT username, 'PUBLIC', 'PUBLIC' FROM accts),
danger (pkg) AS (SELECT column_value FROM TABLE(sys.odcivarchar2list('UTL_FILE','UTL_HTTP','UTL_TCP','UTL_SMTP','UTL_INADDR','HTTPURITYPE','DBMS_LDAP','DBMS_JAVA','DBMS_JOB','DBMS_ADVISOR','DBMS_SCHEDULER','DBMS_SYS_SQL','DBMS_RANDOM_FILE')))   -- free-only: DBMS_ADVISOR is listed as dangerous, not used
SELECT 'ACL-FAIL ' || msg FROM (
  -- system privileges outside the allowlist, ANY, UNLIMITED TABLESPACE, ADMIN OPTION (direct, via a role, via PUBLIC)
  SELECT a.username || ': system privilege ' || p.privilege || ' via ' || h.via ||
         CASE WHEN p.privilege LIKE '%ANY%' THEN ' (ANY privilege)' WHEN p.privilege = 'UNLIMITED TABLESPACE' THEN ' (unlimited tablespace)' ELSE ' (not on the allowlist)' END AS msg
    FROM accts a JOIN holders h ON h.account = a.username JOIN dba_sys_privs p ON p.grantee = h.holder
   WHERE p.privilege LIKE '%ANY%' OR p.privilege = 'UNLIMITED TABLESPACE'
      OR INSTR(',' || a.allowed_sys || ',', ',' || p.privilege || ',') = 0
  UNION ALL
  SELECT a.username || ': ADMIN OPTION on system privilege ' || p.privilege || ' via ' || h.via
    FROM accts a JOIN holders h ON h.account = a.username JOIN dba_sys_privs p ON p.grantee = h.holder WHERE p.admin_option = 'YES'
  UNION ALL
  -- roles outside the allowlist (any path), DBA by name, ADMIN OPTION on a role
  SELECT a.username || ': role ' || c.role || ' is granted' || CASE WHEN c.role = 'DBA' THEN ' (DBA)' ELSE ' (not on the allowlist)' END
    FROM accts a JOIN closure c ON c.account = a.username
   WHERE INSTR(',' || a.allowed_roles || ',', ',' || c.role || ',') = 0
  UNION ALL
  SELECT r.grantee || ': ADMIN OPTION on role ' || r.granted_role FROM dba_role_privs r WHERE r.admin_option = 'YES' AND r.grantee IN (SELECT username FROM accts)
  UNION ALL
  -- EXECUTE on a dangerous package, by whichever path
  SELECT a.username || ': EXECUTE on ' || t.table_name || ' via ' || h.via
    FROM accts a JOIN holders h ON h.account = a.username JOIN dba_tab_privs t ON t.grantee = h.holder
   WHERE t.privilege = 'EXECUTE' AND t.table_name IN (SELECT pkg FROM danger)
  UNION ALL
  -- object privileges: the app roles touch the owner's tables only (rw: DML, ro: SELECT); the monitor only SELECTs; the ledger only the ledger tables
  SELECT a.username || ': object privilege ' || t.privilege || ' on ' || t.owner || '.' || t.table_name || ' via ' || h.via || ' (outside its allowance)'
    FROM accts a JOIN holders h ON h.account = a.username JOIN dba_tab_privs t ON t.grantee = h.holder
   WHERE h.holder <> 'PUBLIC'
     AND NOT (
          (a.username = 'APP_RW' AND t.owner = 'APP_MIGRATOR' AND t.privilege IN ('SELECT','INSERT','UPDATE','DELETE'))
       OR (a.username = 'APP_RO' AND t.owner = 'APP_MIGRATOR' AND t.privilege = 'SELECT')
       OR (a.username = 'ORA_MONITOR' AND t.privilege = 'SELECT' AND ((t.owner = 'APP_OBS' AND t.table_name IN ('FAILED_LOGONS_5M','ACCOUNT_STATE')) OR t.owner = 'SYS' AND t.table_name IN ('V_$SESSION','V_$PROCESS','V_$LOG_HISTORY','V_$SYSSTAT','V_$INSTANCE','V_$TRANSACTION','V_$UNDOSTAT','V_$PARAMETER','DBA_TABLESPACE_USAGE_METRICS','DBA_TABLESPACES','DBA_TEMP_FREE_SPACE')))
       OR (a.username = 'APP_OBS' AND t.privilege = 'SELECT' AND ((t.owner = 'AUDSYS' AND t.table_name = 'UNIFIED_AUDIT_TRAIL') OR (t.owner = 'SYS' AND t.table_name = 'DBA_USERS')))
       OR (a.username = 'APP_LEDGER' AND t.owner = 'APP_META' AND t.privilege IN ('SELECT','INSERT','UPDATE','DELETE'))
       OR (a.username = 'APP_MIGRATOR' AND t.owner = 'SYS' AND t.table_name = 'APP_DUMP_DIR' AND t.privilege IN ('READ','WRITE'))
       OR (a.username = 'APP_MIGRATOR' AND t.owner = 'SYS' AND t.table_name = 'DBMS_FLASHBACK' AND t.privilege = 'EXECUTE'))
  UNION ALL
  SELECT t.grantee || ': GRANT OPTION on ' || t.owner || '.' || t.table_name FROM dba_tab_privs t WHERE t.grantable = 'YES' AND t.grantee IN (SELECT username FROM accts) AND NOT (t.grantee = 'APP_OBS' AND t.privilege = 'SELECT' AND ((t.owner = 'AUDSYS' AND t.table_name = 'UNIFIED_AUDIT_TRAIL') OR (t.owner = 'SYS' AND t.table_name = 'DBA_USERS')))
  UNION ALL
  -- account state: password authentication only (APP_META has none), the module profile, not expired/locked
  SELECT u.username || ': profile ' || u.profile || ' (expected APP_PROFILE)' FROM dba_users u JOIN accts a ON a.username = u.username WHERE a.username NOT IN ('APP_META','APP_OBS') AND u.profile <> 'APP_PROFILE'
  UNION ALL
  SELECT u.username || ': authentication ' || u.authentication_type || ' (expected PASSWORD)' FROM dba_users u JOIN accts a ON a.username = u.username WHERE a.username NOT IN ('APP_META','APP_OBS') AND u.authentication_type <> 'PASSWORD'
  UNION ALL
  SELECT u.username || ': can be logged into (authentication ' || u.authentication_type || ')' FROM dba_users u WHERE u.username IN ('APP_META','APP_OBS') AND u.authentication_type <> 'NONE'
  UNION ALL
  SELECT u.username || ': account status ' || u.account_status FROM dba_users u JOIN accts a ON a.username = u.username WHERE a.username NOT IN ('APP_META','APP_OBS') AND u.account_status <> 'OPEN'
  UNION ALL
  SELECT u.username || ': account is OPEN with password authentication but is not on the allow list (SYS and the five app accounts)' FROM dba_users u WHERE u.account_status = 'OPEN' AND u.authentication_type = 'PASSWORD' AND u.username NOT IN ('SYS','APP_MIGRATOR','APP_LEDGER','APP_RW','APP_RO','ORA_MONITOR')
  UNION ALL
  SELECT t.username || ': unlimited quota on ' || t.tablespace_name FROM dba_ts_quotas t WHERE t.username IN (SELECT username FROM accts) AND t.max_bytes = -1
) ORDER BY 1;
SELECT 'ACL-DONE accounts=' || COUNT(*) FROM dba_users WHERE username IN ('APP_MIGRATOR','APP_LEDGER','APP_RW','APP_RO','ORA_MONITOR','APP_META','APP_OBS');
