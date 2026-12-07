#!/bin/bash
# seed.sh - demo rows for every table, written as app_rw (the live script, the plan gate and the backup drill read them).
set -eu
# shellcheck source=/dev/null
. /bootstrap/lib.sh
cq_prep app_rw
{ echo "INSERT INTO app.customers_by_id (customer_id, email, name, created_at) VALUES (3f2c1b6e-0000-4000-8000-000000000001, 'a@example.test', 'A', toTimestamp(now()));"
  for i in 1 2 3; do echo "INSERT INTO app.orders_by_customer_month (customer_id, month, created_at, order_id, status, total) VALUES (3f2c1b6e-0000-4000-8000-000000000001, '2026-12', '2026-12-0$i 10:00:00+0000', uuid(), 'open', 1$i.50);"; done
  for i in $(seq 10 59); do echo "INSERT INTO app.readings_by_device_day (device_id, day, ts, metric, value) VALUES ('dev-1', '2026-12-07', '2026-12-07 10:$i:00+0000', 'temp', 20.$i);"; done; } > /tmp/seed.cql
cq app_rw -f /tmp/seed.cql >/dev/null && echo seeded
