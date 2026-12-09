-- decoys only: nothing here is a statement
# DROP TABLE orders;
/* ALTER TABLE orders MODIFY a INT; */
/*+ NO_RANGE_OPTIMIZATION(t) */
SELECT 'x; DROP TABLE orders; TRUNCATE orders' AS a, "GRANT ALL ON *.* TO x" AS b, 'it\'s -- not a comment; DROP TABLE orders' AS c;
SELECT `drop`, `truncate`, `grant` FROM `delete`;
SELECT 1 --1 AS dd;
SELECT 'a\\g b' AS s; -- \g \! not a command in a comment
# \q either
SELECT 'sql_mode' AS decoy;
