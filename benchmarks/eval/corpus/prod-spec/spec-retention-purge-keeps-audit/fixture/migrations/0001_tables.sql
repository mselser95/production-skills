create table events (id bigint primary key, at timestamptz not null, body jsonb);
create table audit_log (id bigint primary key, at timestamptz not null, actor text, action text);
