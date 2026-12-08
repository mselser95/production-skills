# secrets/

One file per account password, named `oracle_<account>_password` (`sys`, `migrator`, `ledger`, `rw`, `ro`, `monitor`), plus `exporter_config.yaml` written by
`bootstrap/exporter-config.sh`. Nothing but `*.example` files and this README is tracked (`.gitignore`).

A value is 12-128 characters from `[A-Za-z0-9_#.+-]` (the reader refuses anything else: the value is put inside a quoted identifier and a connect
string) and must pass the profile's `ora12c_strong_verify_function`: at least 2 upper-case, 2 lower-case, 2 digits and 2 special characters, not the user
name. Generate them with your secret manager; `scripts/oracle-live.sh` uses `Aa1_<16 hex>#Xz_`. Keep the directory `0700`. A password is read by the
scripts from the file and handed to sqlplus on STDIN; it is never on argv and never in the container's environment.
