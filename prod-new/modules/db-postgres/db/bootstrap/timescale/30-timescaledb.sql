-- Timescale variant only (compose.timescale.yml mounts this file).
-- The image's own init script already installs the extension in template1 and
-- the application database; this makes the requirement explicit and idempotent.
CREATE EXTENSION IF NOT EXISTS timescaledb;

-- pg_dump also dumps the extension's configuration tables (_timescaledb_catalog, _timescaledb_config),
-- which app_backup cannot read without pg_read_all_data (deliberately not granted). Read-only grants on
-- exactly those schemas. UNPROVEN until the Timescale leg of CI runs: if a dump still reports
-- `permission denied`, the missing object is named in the backup-sh-exits-0 failure detail.
DO $$
DECLARE s text;
BEGIN
  FOREACH s IN ARRAY ARRAY['_timescaledb_catalog', '_timescaledb_config'] LOOP
    IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = s) THEN
      EXECUTE format('GRANT USAGE ON SCHEMA %I TO app_backup', s);
      EXECUTE format('GRANT SELECT ON ALL TABLES IN SCHEMA %I TO app_backup', s);
      EXECUTE format('GRANT SELECT ON ALL SEQUENCES IN SCHEMA %I TO app_backup', s);
    END IF;
  END LOOP;
END
$$;
