-- throwaway schema the skill's SQL fences are run against by skill-sql-live.sh, ONLY inside the database that script
-- created for itself (never the server's default database); every table the fences name lives here.
-- The extension pg_stat_statements is created by the script, and only when the server preloads it.
DROP SCHEMA IF EXISTS app CASCADE;
DROP SCHEMA IF EXISTS fx CASCADE;
DROP TABLE IF EXISTS public.events, public.groups, public.t, public.addresses;
CREATE SCHEMA app;
CREATE TABLE app.orders (id bigserial PRIMARY KEY, user_id bigint, tenant_id bigint, status text, shop_id bigint, total numeric, created_at timestamptz NOT NULL DEFAULT now());
CREATE INDEX ON app.orders (created_at);
CREATE INDEX ON app.orders (user_id);
CREATE TABLE app.users (id bigint PRIMARY KEY);
CREATE TABLE app.stock (sku text PRIMARY KEY, qty int);
CREATE TABLE app.events (id bigserial PRIMARY KEY, migrated boolean NOT NULL DEFAULT false);
CREATE TABLE app.event_log (id bigserial PRIMARY KEY, payload text, created_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE app.items (id bigint PRIMARY KEY, a int, b text);
CREATE TABLE app.daily (id bigserial, day date, amount numeric);
CREATE TABLE app.addresses (id bigserial PRIMARY KEY, customer_id bigint, city text, zip text);
INSERT INTO app.orders (user_id, tenant_id, status, shop_id, total, created_at) SELECT g%100, g%10, 'open', g%7, g, now() - (g||' minutes')::interval FROM generate_series(1,20000) g;
INSERT INTO app.users SELECT g FROM generate_series(0,99) g;
INSERT INTO app.events SELECT g FROM generate_series(1,100) g;
INSERT INTO app.daily (day, amount) SELECT current_date - g, g FROM generate_series(1,20) g;

-- generic names used by the older, non-playbook fences
CREATE TABLE public.events (id bigserial PRIMARY KEY, created_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.groups (id bigint PRIMARY KEY);
CREATE TABLE public.t (g bigint, ts timestamptz, c int);
CREATE TABLE public.addresses (id bigserial PRIMARY KEY, city text, zip text);
ANALYZE;
