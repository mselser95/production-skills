# Connecting an application

Connect to the PDB service, never to the CDB root: `oracle:1521/FREEPDB1` (easy connect `//host:port/service`). The application accounts are
`APP_RW` (reads and writes the tables of `APP_MIGRATOR`) and `APP_RO`; neither owns anything, so every query names the owner (`app_migrator.orders`) or the
connection sets `ALTER SESSION SET CURRENT_SCHEMA = app_migrator` once at checkout (the session still has only the privileges of its own account).

| Setting | Value | Why |
|---|---|---|
| Service | `FREEPDB1` | work in the PDB; the root refuses ordinary users (`ORA-65096` for a local user) |
| Network encryption | the server REQUIRES native AES256 + SHA256 | `conf/sqlnet.ora`; a client that refuses it cannot connect. Thin/JDBC, ODP.NET and python-oracledb negotiate it by default. This is NOT TLS (no certificate) |
| Connect timeout | 5-10 s (`CONNECT_TIMEOUT` / `TRANSPORT_CONNECT_TIMEOUT`) | the listener is local; a longer wait hides a down database |
| Call timeout | per call, 5-30 s (`oracle.jdbc.ReadTimeout`, `call_timeout`) | a blocked row lock otherwise waits forever |
| Pool maximum | `pool_max x instances <= sessions - 25` | the server derives `sessions` from `processes` (200 -> 322); the module's own accounts and the exporter need about 25. The exporter keeps 2 |
| Isolation | READ COMMITTED (the default) | `SERIALIZABLE` raises `ORA-08177` on a conflict: retry the transaction |
| Bind variables | always | a literal in the text is a new cursor and a hard parse (the live script counts them) |
| Retry | `ORA-00060` (deadlock), `ORA-08177`, `ORA-01555` (long read), `ORA-12170/12541/03113` (network) | `ORA-00054` and `ORA-30006` mean "locked": decide, do not spin |
| Empty string | is NULL | `''` into a NOT NULL column is `ORA-01400`; compare with `IS NULL`, never `= ''` |
| Strings | `VARCHAR2(n CHAR)` | the default is BYTE; the module's tables say CHAR explicitly |
| Time | `TIMESTAMP WITH TIME ZONE`, UTC | `DATE` carries a time part and no zone |
| Money | `NUMBER(12,2)` | exact decimal; the driver maps it to `BigDecimal`/`Decimal` |
