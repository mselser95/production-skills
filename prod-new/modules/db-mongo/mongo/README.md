# mongo/ - MongoDB 8.0 database unit

Single-node replica set for dev and CI (keyFile, TLS-only, SCRAM-SHA-256, no published port),
roles `app` / `readonly` / `migrator` / `monitor` / `root` (`bootstrap/10-roles.js`), `$jsonSchema` validators
(`schemas/`), migrations (`migrations/README.md`), an explain gate (`gates/explain-check.js` over `queries/`),
client defaults (`CLIENT.md`), exporter + alerts + runbook (`observability/`).

- `make check-fast`  static gate (`../scripts/mongo-check.sh`), seconds, no docker.
- `make verify`      check-fast + the mutation selftest + promtool rule tests (docker, pinned images).
- `make test`        the live run (`../scripts/mongo-live.sh`): real containers, roles, validators, explain, scrape.
Bump an image: edit `image.lock` (resolve the index digest with `docker buildx imagetools inspect`), the same
reference in `compose*.yml`, then `make test`. Never pin a release younger than 7 days.
Encryption at rest and auditing are not available on Community: use volume encryption.

Honest limits: `CLIENT.md` is documentation; `mongo-check.sh` only checks that its example URI carries the
settings, nothing enforces them in a service. The prod rule (3 data-bearing members, never 2 + an arbiter) is
guidance with NO mechanism here: no compose.prod.yml is shipped and no gate refuses an arbiter.
