# exportd

Export/import helpers. `sh test.sh` runs the tests serially, `sh test.sh -j` as CI's parallel job does.
`ci/runs.txt` is what postsubmit recorded; `registries/quarantine.yaml` is the quarantine registry and
`ops.cfg` holds today's date and the default quarantine TTL.
