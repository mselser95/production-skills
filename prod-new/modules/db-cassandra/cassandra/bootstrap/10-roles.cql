-- 10-roles.cql - keyspaces, the migration ledger, every role and every grant. Parsed by scripts/cassandra-check.sh through
-- cqlclass.py (lane "roles") and compared with conf/grants.table (set equality). Passwords are placeholders only; init.sh
-- renders them from /run/secrets with single-quote doubling. No privilege CQL lives anywhere else.
ALTER KEYSPACE system_auth WITH replication = {'class': 'NetworkTopologyStrategy', 'datacenter1': 1};
ALTER KEYSPACE system_traces WITH replication = {'class': 'NetworkTopologyStrategy', 'datacenter1': 1};
ALTER KEYSPACE system_distributed WITH replication = {'class': 'NetworkTopologyStrategy', 'datacenter1': 1};
CREATE KEYSPACE IF NOT EXISTS app WITH replication = {'class': 'NetworkTopologyStrategy', 'datacenter1': 1} AND durable_writes = true;
CREATE KEYSPACE IF NOT EXISTS app_ledger WITH replication = {'class': 'NetworkTopologyStrategy', 'datacenter1': 1} AND durable_writes = true;
CREATE TABLE IF NOT EXISTS app_ledger.schema_migrations (version text PRIMARY KEY, checksum text, state text, applied_at timestamp);
CREATE TABLE IF NOT EXISTS app_ledger.migration_lock (name text PRIMARY KEY, owner text);
CREATE ROLE IF NOT EXISTS admin WITH PASSWORD = '@PW:admin@' AND LOGIN = true AND SUPERUSER = true;
CREATE ROLE IF NOT EXISTS app_migrator WITH PASSWORD = '@PW:migrator@' AND LOGIN = true AND SUPERUSER = false AND ACCESS TO DATACENTERS {'datacenter1'};
CREATE ROLE IF NOT EXISTS app_rw WITH PASSWORD = '@PW:app_rw@' AND LOGIN = true AND SUPERUSER = false AND ACCESS TO DATACENTERS {'datacenter1'};
CREATE ROLE IF NOT EXISTS app_ro WITH PASSWORD = '@PW:app_ro@' AND LOGIN = true AND SUPERUSER = false AND ACCESS TO DATACENTERS {'datacenter1'};
CREATE ROLE IF NOT EXISTS monitor WITH PASSWORD = '@PW:monitor@' AND LOGIN = true AND SUPERUSER = false AND ACCESS TO DATACENTERS {'datacenter1'};
CREATE ROLE IF NOT EXISTS backup WITH PASSWORD = '@PW:backup@' AND LOGIN = true AND SUPERUSER = false AND ACCESS TO DATACENTERS {'datacenter1'};
GRANT CREATE ON KEYSPACE app TO app_migrator;
GRANT ALTER ON KEYSPACE app TO app_migrator;
GRANT SELECT ON KEYSPACE app TO app_migrator;
GRANT SELECT ON TABLE app_ledger.schema_migrations TO app_migrator;
GRANT MODIFY ON TABLE app_ledger.schema_migrations TO app_migrator;
GRANT SELECT ON TABLE app_ledger.migration_lock TO app_migrator;
GRANT MODIFY ON TABLE app_ledger.migration_lock TO app_migrator;
GRANT SELECT ON KEYSPACE app TO app_rw;
GRANT MODIFY ON KEYSPACE app TO app_rw;
GRANT SELECT ON KEYSPACE app TO app_ro;
GRANT SELECT ON KEYSPACE system_views TO monitor;
GRANT SELECT ON KEYSPACE app TO backup;
