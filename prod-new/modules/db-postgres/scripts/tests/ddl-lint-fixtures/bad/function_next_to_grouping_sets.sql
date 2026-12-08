SET lock_timeout = '2s';
CREATE VIEW app.g AS SELECT kind, sum(amount) FROM app.ledger GROUP BY GROUPING SETS ((kind), ()), ROLLUP (kind), evilfn(kind);
