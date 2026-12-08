-- stats_demo.sql - the extended-statistics playbook, run by oracle-live.sh as APP_MIGRATOR on a scratch table (DROPPED at the end). Two columns that move
-- together (a city determines its zip) make the optimizer multiply two selectivities and under-estimate the rows; a column-group statistic fixes the estimate.
-- Only DBMS_STATS, EXPLAIN PLAN and DBMS_XPLAN.DISPLAY: no licensed pack. The estimate is the Rows column of the plan.
CREATE TABLE demo_corr AS SELECT level AS id, 'city' || MOD(level, 50) AS city, 'zip' || MOD(level, 50) AS zip FROM dual CONNECT BY level <= 50000;
EXEC DBMS_STATS.GATHER_TABLE_STATS(USER, 'DEMO_CORR');
EXPLAIN PLAN SET STATEMENT_ID = 'before' FOR SELECT COUNT(*) FROM demo_corr WHERE city = 'city7' AND zip = 'zip7';
SELECT 'ESTIMATE before=' || cardinality FROM plan_table WHERE statement_id = 'before' AND operation = 'TABLE ACCESS';
SELECT DBMS_STATS.CREATE_EXTENDED_STATS(USER, 'DEMO_CORR', '(CITY, ZIP)') FROM dual;
EXEC DBMS_STATS.GATHER_TABLE_STATS(USER, 'DEMO_CORR', method_opt => 'FOR ALL COLUMNS SIZE 1 FOR COLUMNS SIZE 1 (CITY, ZIP)');
EXPLAIN PLAN SET STATEMENT_ID = 'after' FOR SELECT COUNT(*) FROM demo_corr WHERE city = 'city7' AND zip = 'zip7';
SELECT 'ESTIMATE after=' || cardinality FROM plan_table WHERE statement_id = 'after' AND operation = 'TABLE ACCESS';
SELECT 'ACTUAL=' || COUNT(*) FROM demo_corr WHERE city = 'city7' AND zip = 'zip7';
DROP TABLE demo_corr PURGE;
