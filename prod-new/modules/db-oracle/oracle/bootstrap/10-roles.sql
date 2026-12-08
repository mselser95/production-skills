-- 10-roles.sql - accounts, roles, profile, tablespace. Run as SYS (OS authentication, inside the container) with the CURRENT CONTAINER
-- set to the PDB; bootstrap/init.sh checks that first and feeds the passwords as DEFINEs on stdin (never argv, never environment).
-- Oracle model: a schema IS a user. app_migrator owns the application schema (tables, sequences, views); app_rw and app_ro own nothing.
-- No account gets DBA, an ANY privilege, UNLIMITED TABLESPACE, a role other than the two app roles below, or ADMIN/GRANT OPTION.
-- Every statement is idempotent (IF NOT EXISTS, passwords re-applied) so a second run converges.
whenever sqlerror exit failure rollback
set define on verify off feedback off

CREATE TABLESPACE IF NOT EXISTS app_data DATAFILE '/opt/oracle/oradata/FREE/FREEPDB1/app_data01.dbf' SIZE 64M AUTOEXTEND ON NEXT 32M MAXSIZE 4G;

-- a password policy for a template: lock after 5 failures for 15 minutes, a complexity function, a bounded session count
-- SERVICE accounts: PASSWORD_LIFE_TIME is UNLIMITED on purpose. With a life time, the pooled sessions of a service survive the expiry and then every NEW connection fails a year after the
-- last bootstrap (an outage that nothing announces); rotation is a procedure (README, Rotating a password), watched by the OracleAccountExpiry / OracleAccountNotOpen alerts.
-- Password reuse is UNLIMITED on purpose: init.sh re-applies the secret files on every run and a reuse limit makes that fail with ORA-28007 (observed).
-- CREATE PROFILE has no IF NOT EXISTS (ORA-11600, observed): create-if-missing in a block, then ALTER to converge
BEGIN
  EXECUTE IMMEDIATE 'CREATE PROFILE app_profile LIMIT SESSIONS_PER_USER 40';
EXCEPTION WHEN OTHERS THEN IF SQLCODE != -2379 THEN RAISE; END IF;   -- ORA-02379: profile already exists
END;
/
ALTER PROFILE app_profile LIMIT
  FAILED_LOGIN_ATTEMPTS 5 PASSWORD_LOCK_TIME 15/1440 PASSWORD_LIFE_TIME UNLIMITED PASSWORD_GRACE_TIME 14
  PASSWORD_REUSE_MAX UNLIMITED PASSWORD_REUSE_TIME UNLIMITED PASSWORD_VERIFY_FUNCTION ora12c_strong_verify_function
  SESSIONS_PER_USER 40 IDLE_TIME 60;
-- the application schema owner and the ledger owner cannot be logged into: they own objects, nothing connects as them
CREATE USER IF NOT EXISTS app_meta NO AUTHENTICATION DEFAULT TABLESPACE app_data TEMPORARY TABLESPACE temp QUOTA 10M ON app_data;

-- the owner of the monitor's two narrow views (20-hardening.sql): locked and NO AUTHENTICATION, so nobody can log in as it; it owns no table and has no quota
CREATE USER IF NOT EXISTS app_obs NO AUTHENTICATION ACCOUNT LOCK DEFAULT TABLESPACE app_data TEMPORARY TABLESPACE temp;

CREATE ROLE IF NOT EXISTS app_rw_role;
CREATE ROLE IF NOT EXISTS app_ro_role;

CREATE USER IF NOT EXISTS app_migrator IDENTIFIED BY "&pw_migrator" DEFAULT TABLESPACE app_data TEMPORARY TABLESPACE temp QUOTA 3G ON app_data PROFILE app_profile;
ALTER USER app_migrator IDENTIFIED BY "&pw_migrator" ACCOUNT UNLOCK;
GRANT CREATE SESSION, CREATE TABLE, CREATE SEQUENCE, CREATE VIEW TO app_migrator;
-- the owner reads the CURRENT SCN for a consistent export (backup.sh): EXECUTE on this one package, which PUBLIC does not hold on the pinned image (ORA-00904 without it, observed)
GRANT EXECUTE ON sys.dbms_flashback TO app_migrator;

CREATE USER IF NOT EXISTS app_ledger IDENTIFIED BY "&pw_ledger" DEFAULT TABLESPACE app_data TEMPORARY TABLESPACE temp PROFILE app_profile;
ALTER USER app_ledger IDENTIFIED BY "&pw_ledger" ACCOUNT UNLOCK;
GRANT CREATE SESSION TO app_ledger;

CREATE USER IF NOT EXISTS app_rw IDENTIFIED BY "&pw_rw" DEFAULT TABLESPACE app_data TEMPORARY TABLESPACE temp PROFILE app_profile;
ALTER USER app_rw IDENTIFIED BY "&pw_rw" ACCOUNT UNLOCK;
GRANT CREATE SESSION TO app_rw;
GRANT app_rw_role TO app_rw;
ALTER USER app_rw DEFAULT ROLE app_rw_role;

CREATE USER IF NOT EXISTS app_ro IDENTIFIED BY "&pw_ro" DEFAULT TABLESPACE app_data TEMPORARY TABLESPACE temp PROFILE app_profile;
ALTER USER app_ro IDENTIFIED BY "&pw_ro" ACCOUNT UNLOCK;
GRANT CREATE SESSION TO app_ro;
GRANT app_ro_role TO app_ro;
ALTER USER app_ro DEFAULT ROLE app_ro_role;

-- the monitor reads named dictionary views, never SELECT_CATALOG_ROLE (which also exposes the whole dictionary and the audit data)
CREATE USER IF NOT EXISTS ora_monitor IDENTIFIED BY "&pw_monitor" DEFAULT TABLESPACE app_data TEMPORARY TABLESPACE temp PROFILE app_profile;
ALTER USER ora_monitor IDENTIFIED BY "&pw_monitor" ACCOUNT UNLOCK;
GRANT CREATE SESSION TO ora_monitor;
GRANT SELECT ON sys.v_$session TO ora_monitor;
GRANT SELECT ON sys.v_$process TO ora_monitor;
GRANT SELECT ON sys.v_$sysstat TO ora_monitor;
GRANT SELECT ON sys.v_$instance TO ora_monitor;
GRANT SELECT ON sys.v_$transaction TO ora_monitor;
GRANT SELECT ON sys.v_$undostat TO ora_monitor;
GRANT SELECT ON sys.v_$parameter TO ora_monitor;
GRANT SELECT ON sys.dba_tablespace_usage_metrics TO ora_monitor;
GRANT SELECT ON sys.dba_tablespaces TO ora_monitor;
GRANT SELECT ON sys.dba_temp_free_space TO ora_monitor;
GRANT SELECT ON sys.v_$log_history TO ora_monitor;
exit 0
