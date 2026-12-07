#!/usr/bin/env bash
# kafka-check.sh - static gate of the Kafka unit. Hermetic: no docker, no network, no python; a handful of file
# reads and regex matches in one bash process (well under a second). Needs bash >= 4.
#   kafka-check.sh [repo-root]        (default: the parent of this script's directory)
# Prints one `FAIL <RULE>: ...` line per violation, `ok` otherwise; exit 1 on any FAIL.
#
# RULES
#   PIN-LOCK     image.lock: every image has a tag (not latest) and an INDEX digest sha256:<64 hex>; jmx sha256 is 64 hex
#   PIN-COMPOSE  every `image:` in compose*.yml is repo:tag@digest and equals the lock's entry
#   CONF-ACL     allow.everyone.if.no.acl.found=false, authorizer.class.name set (all three server files)
#   CONF-TOPICS  auto.create.topics.enable=false, unclean.leader.election.enable=false
#   CONF-PLAIN   no PLAINTEXT / SASL_PLAINTEXT anywhere in a server file
#   CONF-TLS     ssl.enabled.protocols has no TLSv1, TLSv1.1 or SSL
#   CONF-SUPER   super.users only User:admin and the broker's own cert principal
#   CONF-SECRET  every ssl.*.password is a ${config-provider} reference, never a literal
#   CONF-DUP     no key set twice in a server file
#   CONF-ROLES   dev = broker,controller (the ONLY combined file); prod broker = broker; prod controller = controller
#   CONF-PROD-RF prod broker: RF >= 3, min.insync.replicas >= 2, internal topics RF >= 3, txn min isr >= 2
#   HARDEN       every compose service: user, read_only, cap_drop ALL, no-new-privileges; broker has a healthcheck
#   PORTS        every published port is bound to 127.0.0.1
#   SECRET       no literal password/secret value in compose, conf, bootstrap, .env.example
#   GITIGNORE    kafka/.gitignore ignores .env, tls/, secrets/*, the jmx jar
#   TLS-INIT     bootstrap/init.sh: RSA >= 3072, sha256, no md5/sha1
#   PARITY       every `jmx <name>` in required-metrics.txt is a literal `name:` in jmx-exporter.yml
#   ALERT-METRIC every kafka_* metric an alert uses is in required-metrics.txt
#   ALERT-RUNBOOK every alert has a `## <Alert>` heading in RUNBOOK.md + a runbook_url "RUNBOOK.md#<Alert>" annotation (a
#                runbook_url inside a `|`/`>` block scalar is text, not the key, in the rules AND the test file). Test file kafka.rules.test.yml: EVERY firing
#                `exp_alerts` entry (one per label set, not one per case) carries exactly one exp_annotations runbook_url
#                "RUNBOOK.md#<Alert>"; every alert has a firing case; every alertname with a firing entry exists in kafka.rules.yml
#   EXPORTER-LP  kafka_exporter runs as the least-privilege user `exporter`, never admin
#   COMPOSE-F    compose runs only with explicit -f compose.yml / compose.observability.yml; no override or default file exists
#   CI-WIRED     the Makefile calls every gate (this script, topics check, promtool check+test, buf lint/format, compose config)
if ((BASH_VERSINFO[0] < 4)); then echo "FAIL BASH: needs bash >= 4" >&2; exit 2; fi
set -uo pipefail
root="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
k="$root/kafka"
skipconf=0; [[ ${2:-} == --skip-conf ]] && skipconf=1   # selftest only: it runs kafka_conf.py in its own process
NL=$'\n'
fails=0
fail() { echo "FAIL $1: $2"; fails=$((fails + 1)); }
rd() { # rd <file> : content in $REPLY (empty + FAIL when unreadable)
  if [[ -r $1 ]]; then REPLY="$(<"$1")"; else fail MISSING "$1"; REPLY=""; fi
}
nocomment() { local l out=""; while IFS= read -r l; do [[ $l =~ ^[[:space:]]*# ]] || out+="$l$NL"; done <<<"$1"; REPLY="$out"; }
dupkeys() { # dupkeys <name> <content>: a key set twice is ambiguous (the last one wins in Kafka)
  local seen=" " l key; while IFS= read -r l; do [[ $l =~ ^([A-Za-z0-9._-]+)= ]] || continue; key="${BASH_REMATCH[1]}"
    [[ $seen == *" $key "* ]] && fail CONF-DUP "$1: $key is set twice"; seen+="$key "; done <<<"$2"; }
prop() { # prop <content> <key> : value in $V ("" if absent)
  V=""; local re="(^|$NL)${2//./\\.}=([^$NL]*)"; [[ $1 =~ $re ]] && V="${BASH_REMATCH[2]}"; return 0
}

# ---- image.lock
rd "$k/image.lock"; lock="$REPLY"
declare -A L=()
while IFS= read -r l; do
  [[ $l =~ ^[[:space:]]*# || -z $l ]] && continue
  if [[ $l =~ ^([a-z0-9._/]+)[[:space:]]*=[[:space:]]*(.*)$ ]]; then L[${BASH_REMATCH[1]}]="${BASH_REMATCH[2]}"; else fail PIN-LOCK "bad line: $l"; fi
done <<<"$lock"
for i in kafka exporter buf prometheus; do
  [[ -n ${L[$i.image]:-} && -n ${L[$i.tag]:-} && ${L[$i.tag]} != latest ]] || fail PIN-LOCK "$i: image/tag missing or latest"
  [[ ${L[$i.digest]:-} =~ ^sha256:[0-9a-f]{64}$ ]] || fail PIN-LOCK "$i: digest is not an index sha256 (${L[$i.digest]:-none})"
done
[[ ${L[jmx.sha256]:-} =~ ^[0-9a-f]{64}$ ]] || fail PIN-LOCK "jmx.sha256 is not 64 hex"

# ---- compose files
allcompose=""
for f in compose.yml compose.observability.yml; do
  rd "$k/$f"; c="$REPLY"; allcompose+="$c$NL"
  imgs=0
  while IFS= read -r l; do
    if [[ $l =~ ^[[:space:]]+image:[[:space:]]*(.+)$ ]]; then
      imgs=$((imgs + 1)); ref="${BASH_REMATCH[1]}"; ok=0
      for i in kafka exporter; do [[ $ref == "${L[$i.image]:-?}:${L[$i.tag]:-?}@${L[$i.digest]:-?}" ]] && ok=1; done
      ((ok)) || fail PIN-COMPOSE "$f: $ref is not the image.lock reference"
    fi
  done <<<"$c"
  cnt() { local n=0 re="$1" l; while IFS= read -r l; do [[ $l =~ $re ]] && n=$((n + 1)); done <<<"$c"; REPLY=$n; }
  for pair in 'user:^[[:space:]]+user:|HARDEN' 'read_only:^[[:space:]]+read_only:[[:space:]]*true|HARDEN' 'cap_drop:^[[:space:]]+cap_drop:[[:space:]]*\[ALL\]|HARDEN' 'no-new-privileges:no-new-privileges:true|HARDEN'; do
    what="${pair%%:*}"; re="${pair#*:}"; re="${re%|*}"; cnt "$re"
    ((REPLY >= imgs)) || fail HARDEN "$f: $REPLY of $imgs services set $what"
  done
  while IFS= read -r l; do
    [[ $l =~ ^[[:space:]]+-[[:space:]]+\"?[0-9]+(\.[0-9]+){3}: || $l =~ ^[[:space:]]+-[[:space:]]+\"?[0-9]+:[0-9]+ ]] || continue
    [[ $l =~ \"127\.0\.0\.1: ]] || fail PORTS "$f: port not bound to 127.0.0.1: $l"
  done <<<"$c"
  if [[ $f == compose.yml && ! $c =~ healthcheck: ]]; then fail HARDEN "compose.yml: no healthcheck"; fi
  if [[ $f == compose.observability.yml ]]; then
    [[ $c =~ --sasl\.username=exporter ]] || fail EXPORTER-LP "kafka_exporter is not run as user exporter"
    [[ $c =~ admin ]] && fail EXPORTER-LP "compose.observability.yml mentions admin"
  fi
done

# ---- conf: values.yaml is the source; the files must be byte-identical to its render; rules run on the data
if ((skipconf)); then :
elif python3 -I -c 'import yaml' 2>/dev/null; then
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; sawend=0
  while IFS= read -r l; do
    [[ $l == FAIL\ * ]] && { echo "$l"; fails=$((fails + 1)); }
    [[ $l == kafka_conf:* ]] && sawend=1
  done < <(python3 -I -B "$here/kafka_conf.py" verify "$root" 2>&1)
  ((sawend)) || fail CONF-LOAD "kafka_conf.py did not run to its end line"
else fail CONF-LOAD "python3 with PyYAML is required"; fi
# ---- no env or command override of the pinned config
rd "$k/bootstrap/entrypoint.sh"; ep="$REPLY"
[[ $ep == *'conf=/etc/kafka/conf/server.dev.properties'* && $ep != *KAFKA_CONF* && $ep != *'$@'* && $ep != *'$*'* ]] || fail ENV "entrypoint.sh must use the fixed conf path and no KAFKA_CONF or argument passthrough"
for f in compose.yml compose.observability.yml; do
  rd "$k/$f"
  while IFS= read -r l; do
    if [[ $l =~ ^[[:space:]]+(-[[:space:]]+)?\"?(KAFKA_[A-Za-z0-9_]+) ]]; then
      [[ ${BASH_REMATCH[2]} == KAFKA_HEAP_OPTS || ${BASH_REMATCH[2]} == KAFKA_OPTS ]] || fail ENV "$f: env ${BASH_REMATCH[2]} may override a pinned broker setting"
    fi
    [[ $f == compose.yml && $l =~ ^[[:space:]]+command: ]] && fail ENV "compose.yml: a command: can pass --override to the broker"
  done <<<"$REPLY"
done

# ---- server files
declare -A S=()
for n in dev broker controller; do rd "$k/conf/server.$n.properties"; nocomment "$REPLY"; S[$n]="$REPLY"; c="${S[$n]}"
  dupkeys "$n" "$c"
  prop "$c" allow.everyone.if.no.acl.found; [[ $V == false ]] || fail CONF-ACL "$n: allow.everyone.if.no.acl.found=${V:-unset}"
  prop "$c" authorizer.class.name; [[ -n $V ]] || fail CONF-ACL "$n: authorizer.class.name unset"
  prop "$c" auto.create.topics.enable; [[ $V == false ]] || fail CONF-TOPICS "$n: auto.create.topics.enable=${V:-unset}"
  prop "$c" unclean.leader.election.enable; [[ $V == false ]] || fail CONF-TOPICS "$n: unclean.leader.election.enable=${V:-unset}"
  [[ $c =~ PLAINTEXT ]] && fail CONF-PLAIN "$n: PLAINTEXT listener or protocol"
  prop "$c" ssl.enabled.protocols; [[ -n $V && ! $V =~ (TLSv1(,|$)|TLSv1\.1|SSL) ]] || fail CONF-TLS "$n: ssl.enabled.protocols=${V:-unset}"
  prop "$c" super.users; [[ -n $V && $V =~ ^User:admin(\;User:CN=kafka)?$ ]] || fail CONF-SUPER "$n: super.users=${V:-unset}"
  for key in ssl.keystore.password ssl.truststore.password; do
    prop "$c" $key; [[ $V == '${'* ]] || fail CONF-SECRET "$n: $key is not a config-provider reference"
  done
done
prop "${S[dev]}" process.roles; [[ $V == broker,controller ]] || fail CONF-ROLES "dev: process.roles=$V"
prop "${S[broker]}" process.roles; [[ $V == broker ]] || fail CONF-ROLES "prod broker: process.roles=$V (combined mode is dev only)"
prop "${S[controller]}" process.roles; [[ $V == controller ]] || fail CONF-ROLES "prod controller: process.roles=$V"
for pair in default.replication.factor:3 min.insync.replicas:2 offsets.topic.replication.factor:3 transaction.state.log.replication.factor:3 transaction.state.log.min.isr:2; do
  prop "${S[broker]}" "${pair%:*}"
  [[ $V =~ ^[0-9]+$ ]] && ((V >= ${pair#*:})) || fail CONF-PROD-RF "prod broker: ${pair%:*}=${V:-unset} < ${pair#*:}"
done

# ---- secrets in tree
secretre='([Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]|[Ss][Ee][Cc][Rr][Ee][Tt])[A-Za-z_.]*[[:space:]]*[:=][[:space:]]*"?[^][$"[:space:]]'
for f in compose.yml compose.observability.yml conf/client-admin.properties bootstrap/entrypoint.sh bootstrap/init.sh .env.example; do
  rd "$k/$f"; nocomment "$REPLY"
  while IFS= read -r l; do l="${l//\$\{[^\}]*\}/\$REF}"; [[ $l =~ $secretre ]] && fail SECRET "$f: literal secret value: ${l:0:80}"; done <<<"$REPLY"
done
rd "$k/.gitignore"; gi="$REPLY"
for g in '.env' 'tls/' 'secrets/*' 'observability/jmx/*.jar'; do [[ $NL$gi$NL == *"$NL$g$NL"* ]] || fail GITIGNORE "kafka/.gitignore lacks '$g'"; done

# ---- TLS generation
rd "$k/bootstrap/init.sh"; init="$REPLY"
[[ $init =~ rsa:([0-9]+) ]] && ((BASH_REMATCH[1] >= 3072)) || fail TLS-INIT "init.sh: RSA key under 3072 bits or absent"
[[ $init =~ (^|$NL)umask[[:space:]]+077 ]] || fail TLS-INIT "init.sh: no umask 077 (secrets and keys would be group/world readable)"
[[ $init =~ -sha256 ]] || fail TLS-INIT "init.sh: no -sha256"
[[ $init =~ -(sha1|md5) ]] && fail TLS-INIT "init.sh: weak digest"

# ---- observability parity
rd "$k/observability/required-metrics.txt"; req="$REPLY"
rd "$k/observability/jmx/jmx-exporter.yml"; jmx="$REPLY"
reqnames=" "
while IFS= read -r l; do
  [[ -z $l || $l =~ ^# ]] && continue
  if [[ $l =~ ^(jmx|exporter)[[:space:]]+(kafka_[a-z0-9_]+)$ ]]; then
    src="${BASH_REMATCH[1]}"; nm="${BASH_REMATCH[2]}"; reqnames+="$nm "
    if [[ $src == jmx ]]; then re="(^|$NL)[[:space:]-]*name:[[:space:]]*$nm($NL|$)"; [[ $jmx =~ $re ]] || fail PARITY "$nm has no rule in jmx-exporter.yml"; fi
  else fail PARITY "bad line in required-metrics.txt: $l"; fi
done <<<"$req"
rd "$k/observability/alerts/kafka.rules.yml"; rules="$REPLY"
rd "$k/observability/RUNBOOK.md"; rb="$REPLY"
tmp="$rules"
while [[ $tmp =~ (kafka_[a-z0-9_]+) ]]; do
  m="${BASH_REMATCH[1]}"; [[ $reqnames == *" $m "* ]] || fail ALERT-METRIC "alert rules use $m, not in required-metrics.txt"
  tmp="${tmp//$m/}"
done
# per-alert blocks (`- alert: X` up to the next `- alert:`); comment lines and trailing ` #...` are ignored, so a runbook_url
# counts only as a live key inside THAT block's own `annotations:` map. Same walk over the promtool test file (per alertname).
rb_seen=" "; rb_name=""; rb_cnt=0; rb_val=""; rb_in=0; rb_ind=0; bs_in=0; bs_ind=0; bs_re=':[[:space:]]*[|>][-+0-9]*[[:space:]]*$'
rb_end() {
  [[ -n $rb_name ]] || return 0
  rb_seen+="$rb_name "
  ((rb_cnt == 1)) || fail ALERT-RUNBOOK "alert $rb_name has $rb_cnt runbook_url annotations in its own block, need exactly 1"
  ((rb_cnt == 0)) || [[ $rb_val == "\"RUNBOOK.md#$rb_name\"" ]] || fail ALERT-RUNBOOK "alert $rb_name: runbook_url is $rb_val, need \"RUNBOOK.md#$rb_name\""
  [[ $rb =~ (^|$NL)\#\#[[:space:]]+$rb_name($NL|$) ]] || fail ALERT-RUNBOOK "alert $rb_name has no '## $rb_name' in RUNBOOK.md"
}
while IFS= read -r l; do
  [[ $l =~ ^[[:space:]]*# ]] && continue
  l="${l%%[[:space:]]\#*}"
  [[ -n ${l//[[:space:]]/} ]] || continue
  lt="${l#"${l%%[![:space:]]*}"}"; ind=$((${#l} - ${#lt}))
  if ((bs_in)); then ((ind > bs_ind)) && continue; bs_in=0; fi   # the body of a `key: |` / `key: >` scalar is text, never a key
  lk="${lt#- }"; lk="${lk#"${lk%%[![:space:]]*}"}"; kind=$((${#l} - ${#lk}))   # column of the key, past a `- ` list marker
  if [[ $l =~ $bs_re ]]; then bs_in=1; bs_ind=$kind; fi
  if [[ $l =~ ^[[:space:]]*-[[:space:]]alert:[[:space:]]*([A-Za-z0-9_]+)[[:space:]]*$ ]]; then
    nm="${BASH_REMATCH[1]}"; rb_end; rb_name="$nm"; rb_cnt=0; rb_val=""; rb_in=0; continue
  fi
  [[ -n $rb_name ]] || continue
  if [[ $l =~ ^[[:space:]]*annotations:[[:space:]]*$ ]]; then rb_in=1; rb_ind=$ind; continue; fi
  ((rb_in && ind <= rb_ind)) && rb_in=0
  if ((rb_in)) && [[ $l =~ ^[[:space:]]*runbook_url:[[:space:]]*(.*[^[:space:]])[[:space:]]*$ ]]; then rb_cnt=$((rb_cnt + 1)); rb_val="${BASH_REMATCH[1]}"; fi
done <<<"$rules"
rb_end
rd "$k/observability/alerts/kafka.rules.test.yml"; rt="$REPLY"
tbs_in=0; tbs_ind=0; ta_name=""; ta_ent=0; ta_cnt=0; ta_val=""; ta_fired=" "; ta_ei=-1
ta_end() { # closes the open exp_alerts ENTRY (one label set); a case with two entries is checked twice
  [[ -n $ta_name ]] || return 0
  ((ta_ent)) || return 0
  ta_fired+="$ta_name "
  ((ta_cnt == 1)) && [[ $ta_val == "\"RUNBOOK.md#$ta_name\"" ]] || fail ALERT-RUNBOOK "kafka.rules.test.yml: a firing exp_alerts entry of $ta_name needs exactly one exp_annotations runbook_url \"RUNBOOK.md#$ta_name\" (has $ta_cnt: $ta_val)"
  ta_ent=0; ta_cnt=0; ta_val=""
}
while IFS= read -r l; do
  [[ $l =~ ^[[:space:]]*# ]] && continue
  l="${l%%[[:space:]]\#*}"
  [[ -n ${l//[[:space:]]/} ]] || continue
  lt="${l#"${l%%[![:space:]]*}"}"; ind=$((${#l} - ${#lt}))
  if ((tbs_in)); then ((ind > tbs_ind)) && continue; tbs_in=0; fi   # the body of a `key: |` scalar (a description, a summary) is text, never a key
  lk="${lt#- }"; lk="${lk#"${lk%%[![:space:]]*}"}"; kind=$((${#l} - ${#lk}))
  if [[ $l =~ $bs_re ]]; then tbs_in=1; tbs_ind=$kind; fi
  if [[ $l =~ ^[[:space:]]*-[[:space:]]eval_time: ]]; then ta_end; ta_name=""; ta_ei=-1; continue; fi
  if [[ $l =~ ^[[:space:]]*-[[:space:]]interval: ]]; then ta_end; ta_name=""; ta_ei=-1; continue; fi
  if [[ $l =~ ^[[:space:]]*alertname:[[:space:]]*([A-Za-z0-9_]+)[[:space:]]*$ ]]; then ta_end; ta_name="${BASH_REMATCH[1]}"; ta_ei=-1; continue; fi
  [[ $l =~ ^[[:space:]]*exp_alerts:[[:space:]]*$ ]] && { ta_end; ta_ei=-2; continue; }   # -2: next `- ` line fixes the entry indent
  if ((ta_ei != -1)) && [[ $l =~ ^([[:space:]]*)-[[:space:]] ]]; then
    ta_in=${#BASH_REMATCH[1]}
    if ((ta_ei == -2)); then ta_ei=$ta_in; fi
    if ((ta_in == ta_ei)); then ta_end; ta_ent=1; ta_cnt=0; ta_val=""; fi
  fi
  if ((ta_ent)) && [[ $l =~ ^[[:space:]]*(-[[:space:]]+)?runbook_url:[[:space:]]*(.*[^[:space:]])[[:space:]]*$ ]]; then ta_cnt=$((ta_cnt + 1)); ta_val="${BASH_REMATCH[2]}"; fi
done <<<"$rt"
ta_end
for a in $rb_seen; do [[ $ta_fired == *" $a "* ]] || fail ALERT-RUNBOOK "kafka.rules.test.yml has no firing case carrying runbook_url for alert $a"; done
for a in $ta_fired; do [[ $rb_seen == *" $a "* ]] || fail ALERT-RUNBOOK "kafka.rules.test.yml has a firing case for alert $a, which kafka.rules.yml does not define"; done

[[ $reqnames == *" kafka_consumergroup_lag "* && $reqnames == *" kafka_server_under_min_isr_partitions "* ]] || fail PARITY "required-metrics.txt is empty or lost its core metrics"
[[ $rules == *"- alert: "* ]] || fail ALERT-RUNBOOK "kafka.rules.yml has no alerts"

# ---- compose is only ever invoked with explicit -f files; no implicit override/default file may exist
for o in compose.override.yml compose.override.yaml docker-compose.override.yml docker-compose.override.yaml compose.yaml docker-compose.yml docker-compose.yaml; do
  [[ -e $k/$o ]] && fail COMPOSE-F "$o would be merged or picked up implicitly"
done
for f in "$k/Makefile" "$root/scripts/kafka-up.sh" "$root/scripts/kafka-live.sh"; do
  [[ -r $f ]] || continue
  while IFS= read -r l; do
    [[ $l == *"docker compose"* || $l =~ ^[[:space:]]*f=\( ]] || continue
    [[ $l == *'"${f[@]}"'* || $l == *"-f compose.yml"* ]] || fail COMPOSE-F "$f: a compose call without explicit -f files: ${l:0:80}"
    tmp="$l"
    fre='-f[[:space:]]+([^[:space:])]+)'
    while [[ $tmp =~ $fre ]]; do
      m0="${BASH_REMATCH[0]}"; n="${BASH_REMATCH[1]}"
      [[ $n == compose.yml || $n == compose.observability.yml ]] || fail COMPOSE-F "$f: -f $n is not an allowed compose file"
      tmp="${tmp#*"$m0"}"
    done
  done <"$f"
done

# ---- the Makefile calls every gate
rd "$k/Makefile"; mk="$REPLY"
[[ $mk == *--skip-conf* ]] && fail CI-WIRED "Makefile passes --skip-conf: the gate must run the conf checks"
for g in 'kafka-check.sh' 'kafka-py.sh check' 'check rules' 'test rules' 'lint' 'format' 'config -q'; do
  [[ $mk == *"$g"* ]] || fail CI-WIRED "Makefile never runs '$g'"
done

if ((fails)); then echo "kafka-check: FAIL $fails"; exit 1; fi
echo "kafka-check: ok"
