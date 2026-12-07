# migrations/

Forward-only, numbered `NNNN_snake_case.sql`, contiguous from 0001. `bootstrap/migrate.sh` applies them in
order and records `(version, name, sha256)` in `schema_migrations`. It refuses a gap, a duplicate, an
out-of-order file and a changed checksum of an applied file. Never edit an applied file: add the next number.
A rollback is a new forward migration (or a restore), never a "down" section.
