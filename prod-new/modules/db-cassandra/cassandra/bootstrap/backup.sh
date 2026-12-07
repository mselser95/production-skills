#!/bin/bash
# backup.sh - inside the tools container.
#   backup.sh backup ID                 nodetool snapshot of keyspace app (JMX user backup) + schema dump + per-table rows/checksum
#   backup.sh restore ID KEYSPACE       restore into a FRESH keyspace on the same node and compare rows and checksum
# The checksum is sha256 over the SORTED `COPY ... TO STDOUT` lines of each table (no TTL/tombstone state), so it proves the
# visible rows, not sstable bytes. Snapshots are hard links: they are a backup only once copied OFF the data volume (/backups here).
set -eu
# shellcheck source=/dev/null
. /bootstrap/lib.sh
D=/var/lib/cassandra/data
tables() { cq_val_all "$1" "SELECT table_name FROM system_schema.tables WHERE keyspace_name='$2'"; }
cq_val_all() { cq "$1" -e "$2" | awk 'f&&NF&&$1!~/^\(/{print $1} /^-+$/{f=1}'; }
sums() { # USER KEYSPACE TABLE -> "rows sha"
  local o; o=$(cq "$1" -e "COPY $2.$3 TO STDOUT" | grep -vE '^(Using|Processed|[0-9]+ rows exported)' | LC_ALL=C sort)
  printf '%s %s\n' "$(printf '%s' "$o" | grep -c . || true)" "$(printf '%s\n' "$o" | sha256sum | cut -d' ' -f1)"
}
case ${1:?} in
backup)
  id=${2:?}; [[ $id =~ ^[A-Za-z0-9_-]+$ ]] || { echo "bad id" >&2; exit 2; }
  cq_prep backup "$S/cassandra_backup_password"
  out=/backups/$id; mkdir -p "$out/data"; : > "$out/manifest.txt"
  nt backup snapshot -t "$id" app >/dev/null
  cq backup -e 'DESCRIBE KEYSPACE app' > "$out/schema.cql"
  for t in $(tables backup app); do
    mkdir -p "$out/data/$t"
    cp -a "$D"/app/"$t"-*/snapshots/"$id"/. "$out/data/$t/"
    echo "$t $(sums backup app "$t")" >> "$out/manifest.txt"
  done
  nt backup clearsnapshot -t "$id" >/dev/null
  printf 'cassandra_backup_last_success_timestamp_seconds %s\n' "$(date +%s)" > /backups/backup_last_success.prom
  echo "backup $id: $(wc -l < "$out/manifest.txt") tables"; cat "$out/manifest.txt";;
restore)
  id=${2:?}; ks=${3:?}; if ! [[ $ks =~ ^[a-z][a-z0-9_]*$ ]] || [ "$ks" = app ]; then echo "restore target must be a fresh keyspace other than app" >&2; exit 2; fi
  cq_prep admin; out=/backups/$id
  [ -z "$(tables admin "$ks")" ] || { echo "restore: $ks already has tables" >&2; exit 1; }
  python3 -I -c '
import re,sys
s=open(sys.argv[1]).read()
s=re.sub(r"CREATE KEYSPACE app\b", "CREATE KEYSPACE "+sys.argv[2], s)
s=re.sub(r"\bapp\.", sys.argv[2]+".", s)
s=re.sub(r"(?s)CREATE INDEX .*?;\n", "", s)
print(s)' "$out/schema.cql" "$ks" > /tmp/restore.cql
  cq admin -f /tmp/restore.cql >/dev/null; agree admin
  fail=0
  while read -r t rows sha; do
    dir=$(echo "$D/$ks/$t"-*); cp -a "$out/data/$t/." "$dir/"
    nt admin refresh "$ks" "$t" >/dev/null
    got=$(sums admin "$ks" "$t")
    if [ "$got" = "$rows $sha" ]; then echo "restore OK $t rows=$rows sha256=$sha"; else echo "restore MISMATCH $t want '$rows $sha' got '$got'" >&2; fail=1; fi
  done < "$out/manifest.txt"
  exit $fail;;
*) echo "usage: backup.sh backup ID | restore ID KEYSPACE" >&2; exit 2;;
esac
