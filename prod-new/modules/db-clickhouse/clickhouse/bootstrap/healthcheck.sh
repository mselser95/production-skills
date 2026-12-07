#!/bin/sh
# healthcheck.sh - healthy only when the TLS listener answers a real query over a VERIFIED connection (certificate checked against
# the CA, host name localhost). The login is the loopback-only admin; its client config lives in tmpfs, mode 0600, and holds the
# password, so nothing is on argv or in the environment.
set -eu
umask 077
c=$(mktemp)
trap 'rm -f "$c"' EXIT
pw=$(cat /run/secrets/ch_admin_password)
esc=$(printf '%s' "$pw" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')
printf '<config><user>ch_admin</user><password>%s</password><host>localhost</host><port>9440</port><secure>true</secure><openSSL><client><caConfig>/run/secrets/ch_ca</caConfig><verificationMode>strict</verificationMode><loadDefaultCAFile>false</loadDefaultCAFile><invalidCertificateHandler><name>RejectCertificateHandler</name></invalidCertificateHandler></client></openSSL></config>' "$esc" >"$c"
clickhouse-client --config-file "$c" -q 'SELECT 1' >/dev/null

