-- a realistic migration: new tables, constraints, partitions, seed upserts, reporting views. Every parenthesis that is SYNTAX (not a call) must pass,
-- and every call must be on the allowlist; zero suppressions. Forms: upsert, GROUPING SETS/ROLLUP/CUBE, window functions, CASE, casts, type
-- modifiers, partitions, constraints, identity, JSON/XML constructors, LIKE/SIMILAR TO, OVERLAPS, BETWEEN SYMMETRIC, FETCH, TABLESAMPLE.
SET lock_timeout = '2s';
CREATE TABLE app.accounts (
  id          bigint GENERATED ALWAYS AS IDENTITY (START WITH 1000 INCREMENT BY 1) PRIMARY KEY,
  code        varchar(32) NOT NULL,
  name        character varying(120) NOT NULL,
  balance     numeric(18, 2) NOT NULL DEFAULT 0,
  rate        float(24),
  opened_at   timestamptz(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  opened_loc  timestamp(0) DEFAULT LOCALTIMESTAMP(0),
  open_time   time(2) DEFAULT CURRENT_TIME(2),
  open_ltime  time(2) DEFAULT LOCALTIME(2),
  tags        text[] NOT NULL DEFAULT ARRAY['a', 'b'],
  meta        jsonb NOT NULL DEFAULT jsonb_build_object('k', 1),
  slug        text GENERATED ALWAYS AS (lower(btrim(name))) STORED,
  CONSTRAINT accounts_code_key UNIQUE (code),
  CONSTRAINT accounts_balance_ck CHECK (balance >= 0 AND (rate IS NULL OR rate BETWEEN 0 AND 1)),
  CONSTRAINT accounts_name_ck CHECK (name NOT LIKE ('%' || '!') AND code SIMILAR TO ('[A-Z]+') AND code ILIKE ('a%')),
  EXCLUDE USING gist (code WITH =)
);
CREATE TABLE app.ledger (
  id         bigint NOT NULL,
  account_id bigint NOT NULL REFERENCES app.accounts (id) ON DELETE SET NULL (account_id),
  amount     numeric(18, 2) NOT NULL,
  booked_on  date NOT NULL,
  kind       text NOT NULL,
  PRIMARY KEY (id, booked_on),
  FOREIGN KEY (account_id) REFERENCES app.accounts (id)
) PARTITION BY RANGE (booked_on);
CREATE TABLE app.ledger_2026 PARTITION OF app.ledger FOR VALUES FROM ('2026-01-01') TO ('2027-01-01');
CREATE TABLE app.ledger_h PARTITION OF app.ledger FOR VALUES FROM ('2027-01-01') TO ('2028-01-01') PARTITION BY HASH (id);
CREATE TABLE app.by_kind (kind text, n int) PARTITION BY LIST (kind);
CREATE TABLE app.by_kind_a PARTITION OF app.by_kind FOR VALUES IN ('a', 'b');
CREATE TABLE app.by_hash (id int) PARTITION BY HASH (id);
CREATE TABLE app.by_hash_0 PARTITION OF app.by_hash FOR VALUES WITH (MODULUS 4, REMAINDER 0);
CREATE TYPE app.mood AS ENUM ('sad', 'ok', 'happy');
CREATE INDEX ledger_acct_idx ON app.ledger USING btree (account_id, lower(kind)) INCLUDE (amount) WHERE (amount > 0);
INSERT INTO app.accounts (code, name, balance) VALUES ('A1', 'First', 10), ('B2', 'Second', 20)
  ON CONFLICT (code) DO UPDATE SET balance = EXCLUDED.balance + 1, name = coalesce(EXCLUDED.name, 'x');
INSERT INTO app.accounts (code, name) VALUES ('C3', 'Third') ON CONFLICT ON CONSTRAINT accounts_code_key DO NOTHING;
UPDATE app.accounts SET (balance, rate) = (0, 0.5) WHERE code IN ('A1', 'B2') AND balance BETWEEN SYMMETRIC 100 AND 1;
UPDATE app.accounts SET rate = CASE WHEN balance > 10 THEN round(balance / 3, 2) ELSE NULL END WHERE id IS NOT NULL;
DELETE FROM app.ledger WHERE (booked_on, booked_on) OVERLAPS (DATE '2020-01-01', DATE '2020-02-01');
CREATE VIEW app.account_totals (kind, total) AS
  SELECT kind, sum(amount) FROM app.ledger GROUP BY GROUPING SETS ((kind), ());
CREATE VIEW app.by_roll AS SELECT kind, booked_on, count(*) AS n FROM app.ledger GROUP BY ROLLUP (kind, booked_on);
CREATE VIEW app.by_cube AS SELECT kind, booked_on, count(*) AS n FROM app.ledger GROUP BY CUBE (kind, booked_on) HAVING (count(*) > 0);
CREATE VIEW app.ranked AS
  SELECT id, amount,
         row_number() OVER (PARTITION BY kind ORDER BY amount DESC) AS rn,
         sum(amount) FILTER (WHERE amount > 0) OVER (PARTITION BY kind) AS pos,
         lag(amount) OVER w AS prev, rank() OVER w AS rk
  FROM app.ledger WINDOW w AS (PARTITION BY kind ORDER BY booked_on)
  ORDER BY id LIMIT (10) OFFSET (0);
CREATE VIEW app.fetched AS SELECT id FROM app.ledger ORDER BY id FETCH FIRST 5 ROWS ONLY;
CREATE VIEW app.sampled AS SELECT id FROM app.ledger TABLESAMPLE BERNOULLI (10) REPEATABLE (42);
CREATE VIEW app.casts AS SELECT CAST(amount AS numeric(10, 2)) AS a, amount::numeric(10, 2) AS b, amount::text AS c, now() AS at, extract(year FROM booked_on) AS y,
  substring(kind FROM 1 FOR 2) AS s, position('a' IN kind) AS pos, trim(BOTH ' ' FROM kind) AS tr, overlay(kind PLACING 'x' FROM 1 FOR 1) AS ov,
  normalize(kind) AS nf, kind COLLATE "C" AS kc, COLLATION FOR (kind) AS cf, (booked_on AT TIME ZONE ('UTC')) AS utc
  FROM app.ledger;
CREATE VIEW app.js AS SELECT JSON_OBJECT('k': kind), JSON_ARRAY(1, 2), JSON_OBJECTAGG(kind: amount), JSON_VALUE(meta, '$.k'), JSON_QUERY(meta, '$.a'), JSON_EXISTS(meta, '$.a'),
  xmlelement(NAME a), jsonb_build_array(1, 2), to_jsonb(kind)
  FROM app.ledger, app.accounts GROUP BY kind, meta;
CREATE VIEW app.jt AS SELECT jt.* FROM app.accounts, JSON_TABLE(meta, '$' COLUMNS (k int PATH '$.k')) AS jt;
CREATE VIEW app.exists_v AS SELECT id FROM app.accounts a WHERE EXISTS (SELECT 1 FROM app.ledger l WHERE l.account_id = a.id) AND NOT EXISTS (SELECT 1 FROM app.ledger l2 WHERE l2.id = -1)
  AND id = ANY (ARRAY[1, 2]) AND id <> ALL (ARRAY[3]) AND (id, code) IN ((1, 'A'), (2, 'B')) AND ROW(id, code) IS DISTINCT FROM ROW(0, 'z');
CREATE VIEW app.joined AS SELECT a.id FROM app.accounts a JOIN (SELECT account_id FROM app.ledger) l ON (l.account_id = a.id) LEFT JOIN LATERAL (SELECT 1 AS one) x ON (true) UNION (SELECT 1) INTERSECT (SELECT 1) EXCEPT (SELECT 2);
CREATE VIEW app.series AS SELECT g FROM generate_series(1, 10) AS g(n), unnest(ARRAY[1, 2]) WITH ORDINALITY AS u(v, ord), ROWS FROM (generate_series(1, 2)) AS r(x) CROSS JOIN LATERAL (VALUES (1), (2)) AS vv(c);
CREATE TABLE app.items AS SELECT id, amount FROM app.ledger WHERE (amount > 0);
CREATE FUNCTION app.touch() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN NEW.opened_at := now(); RETURN NEW; END $$;
CREATE TRIGGER accounts_touch BEFORE UPDATE ON app.accounts FOR EACH ROW WHEN (OLD.* IS DISTINCT FROM NEW.*) EXECUTE FUNCTION app.touch();
GRANT SELECT (id, code), UPDATE (name) ON app.accounts TO app_reader;
COMMENT ON TABLE app.accounts IS 'accounts (the parentheses here are text)';
