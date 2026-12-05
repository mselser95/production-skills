# Migrations convention

- Files `NNNN_snake_name.js`, four digits, applied in order by `bootstrap/migrate.js` as the
  `migrator` role (the only role with createIndex / collMod). Applied names live in `app.schema_migrations`.
- Roll forward. Every migration is idempotent (it can run twice). `down` scripts are a dev luxury.
- A validator change is a `collMod` inside a migration. On existing data: audit with
  `find({ $nor: [{ $jsonSchema: <schema> }] })`, then `validationAction: "warn"` / `validationLevel: "moderate"`,
  then `error` / `strict`.
- Declarative inputs: `schemas/<collection>.json` (validator), `indexes/<collection>.json`, and
  `queries/<collection>.json` (the explain gate's workload). Add an index for every query you add.
