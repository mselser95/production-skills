-- 20-drop-default.cql - run as the new superuser after it exists: the default cassandra/cassandra role must not stay usable.
DROP ROLE IF EXISTS cassandra;
