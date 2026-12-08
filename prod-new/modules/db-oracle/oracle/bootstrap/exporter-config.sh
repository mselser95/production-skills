#!/usr/bin/env bash
# exporter-config.sh OUTFILE - host side: write the exporter's config file with the monitor account's login, mode 0444 inside a 0700 directory
# (the container user is not the file's owner; the directory is what keeps it private). The password is read from its secret file; it is never on argv.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
. "$here/lib.sh"
out=${1:?usage: exporter-config.sh OUTFILE}
pw=$(read_secret "${ORACLE_SECRETS_DIR:-$here/../secrets}/oracle_monitor_password")
umask 077
{
  printf 'databases:\n  default:\n    username: ora_monitor\n    password: "%s"\n    url: oracle:1521/FREEPDB1\n    queryTimeout: 5\n    connMaxLifetime: 1m\n    maxOpenConns: 2\n    maxIdleConns: 2\n' "$pw"
  printf 'metrics:\n  default: /etc/exporter/metrics.toml\nlog:\n  level: info\n  format: logfmt\n  destination: /dev/stderr\nweb:\n  listenAddresses: [":9161"]\n'
} >"$out"
chmod 0444 "$out"
