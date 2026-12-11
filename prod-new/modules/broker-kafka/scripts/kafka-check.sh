#!/usr/bin/env bash
# kafka-check.sh - static gate of the Kafka unit. Hermetic: no docker, no network, no python; a handful of file
# reads and regex matches in one bash process (well under a second).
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
#   ALERT-RUNBOOK every alert has a `## <Alert>` heading in RUNBOOK.md (a heading in a code fence or an HTML comment is text) + a
#                runbook_url "RUNBOOK.md#<Alert>" annotation (a runbook_url inside a `|`/`>` block scalar, with or without an anchor/tag
#                before the indicator, is text, not the key, in the rules AND the test file). Test file kafka.rules.test.yml, per
#                alert_rule_test item (keys in any order): exp_alerts is QUIET (`[]`, `[ ]`, comment cut first), FIRING (a non-empty flow
#                list, or a block list under the key, also with a comment on the key line) or UNDECLARED (omitted key, bare key, null, ~:
#                the pinned rule tool reads all of them like `[]`): one finding per undeclared alert; the key twice in one case is a
#                finding; EVERY firing entry (one per label set) has exp_labels carrying the rule's severity and exactly one
#                exp_annotations runbook_url "RUNBOOK.md#<Alert>"; every alert has a firing case; every alertname with a firing entry
#                exists in kafka.rules.yml
#   Rules that decide what RUNS read the file WITHOUT its comment lines (entrypoint, compose, init.sh, the Makefile's check-fast
#   recipe, a trailing comment on a compose call); every rsa:<bits> in init.sh counts; a `!` line cannot re-include a .gitignore entry.
# THREAT MODEL: a guard against honest drift and plausible mistakes (a link moved into a description, a gate commented out, a
# case left half-written), not a sandbox against a deliberately evasive author; it stops at the classes listed above. The Makefile reader is
# NOT a make implementation: it follows check-fast: lines, one level of prerequisite targets and one level of a simple variable; anything else
# (a function call, a pattern, an include, a second variable level) is ONE CI-WIRED finding asking to name the gates on a check-fast: line.
#   EXPORTER-LP  kafka_exporter runs as the least-privilege user `exporter`, never admin
#   NO-ARGV-PW   no password on a command line or in an environment: compose has no --sasl.password / SASL_USER_PASSWORD / KAFKA_EXPORTER_PASSWORD (the exporter reads
#                `@/run/secrets/exporter_args`), kafka-up.sh exports no password, kafka-live.sh creates SCRAM users with --add-config-file, never `password=` in an argument
#   COMPOSE-F    compose runs only with explicit -f compose.yml / compose.observability.yml; no override or default file exists
#   CI-WIRED     the Makefile calls every gate (this script, topics check, promtool check+test, buf lint/format, compose config)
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
# Maps (bash 3.2 has no associative arrays): one pair of parallel arrays, keys namespaced by a one-letter prefix (L lock, S server file, E severities, U undeclared).
kvk=(); kvv=()
kvi_() { local i; KI=-1; for ((i = 0; i < ${#kvk[@]}; i++)); do [[ ${kvk[i]} == "$1" ]] && { KI=$i; return 0; }; done; return 1; }
kvget_() { REPLY=""; kvi_ "$1" && REPLY="${kvv[KI]}"; return 0; }   # kvget_ <map><key> : value in $REPLY ("" if absent)
kvset_() { if kvi_ "$1"; then kvv[KI]="$2"; else kvk+=("$1"); kvv+=("$2"); fi; }
kvadd_() { kvget_ "$1"; kvset_ "$1" "$REPLY$2"; }
nocomment() { local l out=""; while IFS= read -r l; do [[ $l =~ ^[[:space:]]*# ]] || out+="$l$NL"; done <<<"$1"; REPLY="$out"; }
dupkeys() { # dupkeys <name> <content>: a key set twice is ambiguous (the last one wins in Kafka)
  local seen=" " l key; while IFS= read -r l; do [[ $l =~ ^([A-Za-z0-9._-]+)= ]] || continue; key="${BASH_REMATCH[1]}"
    [[ $seen == *" $key "* ]] && fail CONF-DUP "$1: $key is set twice"; seen+="$key "; done <<<"$2"; }
prop() { # prop <content> <key> : value in $V ("" if absent)
  V=""; local re="(^|$NL)${2//./\\.}=([^$NL]*)"; [[ $1 =~ $re ]] && V="${BASH_REMATCH[2]}"; return 0
}
# The YAML files (rules, tests, jmx rules) are read as STRUCTURE, not text: comment lines, ` #` comments and the bodies of block scalars (`key: |`,
# `key: >-`, `key: !!str |`, `key: &a |`) are dropped first (yl), so a link or a key sitting in a description is never seen.
# Values are compared unquoted ("RUNBOOK.md#X", 'RUNBOOK.md#X' and RUNBOOK.md#X are the same value).
bs_re=':[[:space:]]*([&!][^[:space:]]*[[:space:]]+)*[|>][-+0-9]*[[:space:]]*$'
cutc() { # cutc <line>: REPLY = the line without a trailing ` #...` comment; a # inside a quoted scalar ("..." or '...', opened at a token start) is text
  local s="$1" i c p q="" n=${#1}; REPLY="$s"
  [[ $s == *[[:space:]]#* ]] || return 0
  for ((i = 0; i < n; i++)); do
    c="${s:i:1}"; p=" "; ((i)) && p="${s:i-1:1}"
    if [[ -n $q ]]; then
      if [[ $q == \" && $c == \\ ]]; then i=$((i + 1)); elif [[ $c == "$q" ]]; then q=""; fi
      continue
    fi
    if [[ ($c == \" || $c == "'") && ($p == [[:space:]] || $p == "[" || $p == "{" || $p == "," || $p == ":") ]]; then q="$c"; continue; fi
    if [[ $c == "#" && $p == [[:space:]] ]]; then REPLY="${s:0:i}"; return 0; fi
  done
}
YI=(); YT=()
yl() { # yl <content>: YI[]/YT[] = indent and text of every structural line
  YI=(); YT=(); local l lt lk ind kind bs=0 bsind=0
  while IFS= read -r l; do
    [[ $l =~ ^[[:space:]]*# ]] && continue
    cutc "$l"; l="$REPLY"
    [[ -n ${l//[[:space:]]/} ]] || continue
    lt="${l#"${l%%[![:space:]]*}"}"; ind=$((${#l} - ${#lt}))
    if ((bs)); then ((ind > bsind)) && continue; bs=0; fi
    lk="${lt#-}"; lk="${lk#"${lk%%[![:space:]]*}"}"; kind=$((${#l} - ${#lk}))   # column of the key, past a `- ` list marker
    [[ $l =~ $bs_re ]] && { bs=1; bsind=$kind; }
    YI+=("$ind"); YT+=("${lt%"${lt##*[![:space:]]}"}")
  done <<<"$1"
}
unq() { REPLY="$1"; if [[ $1 =~ ^\"(.*)\"$ || $1 =~ ^\'(.*)\'$ ]]; then REPLY="${BASH_REMATCH[1]}"; fi; }   # one pair of surrounding quotes

# ---- image.lock
rd "$k/image.lock"; lock="$REPLY"
while IFS= read -r l; do
  [[ $l =~ ^[[:space:]]*# || -z $l ]] && continue
  if [[ $l =~ ^([a-z0-9._/]+)[[:space:]]*=[[:space:]]*(.*)$ ]]; then kvset_ "L${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; else fail PIN-LOCK "bad line: $l"; fi
done <<<"$lock"
for i in kafka exporter buf prometheus; do
  kvget_ "L$i.image"; l_img="$REPLY"; kvget_ "L$i.tag"; l_tag="$REPLY"; kvget_ "L$i.digest"; l_dig="$REPLY"
  [[ -n $l_img && -n $l_tag && $l_tag != latest ]] || fail PIN-LOCK "$i: image/tag missing or latest"
  [[ $l_dig =~ ^sha256:[0-9a-f]{64}$ ]] || fail PIN-LOCK "$i: digest is not an index sha256 (${l_dig:-none})"
done
kvget_ Ljmx.sha256; [[ $REPLY =~ ^[0-9a-f]{64}$ ]] || fail PIN-LOCK "jmx.sha256 is not 64 hex"

# ---- compose files
allcompose=""
for f in compose.yml compose.observability.yml; do
  rd "$k/$f"; c="$REPLY"; allcompose+="$c$NL"
  imgs=0
  while IFS= read -r l; do
    if [[ $l =~ ^[[:space:]]+image:[[:space:]]*(.+)$ ]]; then
      imgs=$((imgs + 1)); ref="${BASH_REMATCH[1]}"; ok=0
      for i in kafka exporter; do kvget_ "L$i.image"; l_img="${REPLY:-?}"; kvget_ "L$i.tag"; l_tag="${REPLY:-?}"; kvget_ "L$i.digest"; [[ $ref == "$l_img:$l_tag@${REPLY:-?}" ]] && ok=1; done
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
  nocomment "$c"; cn="$REPLY"   # a rule about what the file DOES is read without its comment lines
  if [[ $f == compose.yml && ! $cn =~ healthcheck: ]]; then fail HARDEN "compose.yml: no healthcheck"; fi
  if [[ $f == compose.observability.yml ]]; then
    [[ $cn =~ --sasl\.username=exporter ]] || fail EXPORTER-LP "kafka_exporter is not run as user exporter"
    [[ $cn =~ admin ]] && fail EXPORTER-LP "compose.observability.yml mentions admin"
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
rd "$k/bootstrap/entrypoint.sh"; nocomment "$REPLY"; ep="$REPLY"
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
for n in dev broker controller; do rd "$k/conf/server.$n.properties"; nocomment "$REPLY"; kvset_ "S$n" "$REPLY"; c="$REPLY"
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
kvget_ Sdev; prop "$REPLY" process.roles; [[ $V == broker,controller ]] || fail CONF-ROLES "dev: process.roles=$V"
kvget_ Sbroker; prop "$REPLY" process.roles; [[ $V == broker ]] || fail CONF-ROLES "prod broker: process.roles=$V (combined mode is dev only)"
kvget_ Scontroller; prop "$REPLY" process.roles; [[ $V == controller ]] || fail CONF-ROLES "prod controller: process.roles=$V"
for pair in default.replication.factor:3 min.insync.replicas:2 offsets.topic.replication.factor:3 transaction.state.log.replication.factor:3 transaction.state.log.min.isr:2; do
  kvget_ Sbroker; prop "$REPLY" "${pair%:*}"
  [[ $V =~ ^[0-9]+$ ]] && ((V >= ${pair#*:})) || fail CONF-PROD-RF "prod broker: ${pair%:*}=${V:-unset} < ${pair#*:}"
done

# ---- no password on an argv or in an environment (the exporter's argument file, kafka-configs --add-config-file)
rd "$k/compose.observability.yml"; nocomment "$REPLY"; cn="$REPLY"
[[ $cn =~ sasl\.password|SASL_USER_PASSWORD|KAFKA_EXPORTER_PASSWORD ]] && fail NO-ARGV-PW "compose.observability.yml: a password flag or variable (use the @file argument)"
[[ $cn =~ @/run/secrets/exporter_args ]] || fail NO-ARGV-PW "compose.observability.yml: the exporter does not read @/run/secrets/exporter_args"
rd "$root/scripts/kafka-up.sh"; nocomment "$REPLY"
[[ $REPLY =~ export[[:space:]]+KAFKA_EXPORTER_PASSWORD|KAFKA_EXPORTER_PASSWORD= ]] && fail NO-ARGV-PW "kafka-up.sh: exports a password"
rd "$root/scripts/kafka-live.sh"; nocomment "$REPLY"
[[ $REPLY =~ [\[\ ,\'\"]password=\$\{?PW ]] && fail NO-ARGV-PW "kafka-live.sh: a password= argument (kafka-configs --add-config-file instead)"
[[ $REPLY =~ add-config-file ]] || fail NO-ARGV-PW "kafka-live.sh: SCRAM users are not created with --add-config-file"

# ---- secrets in tree
secretre='([Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]|[Ss][Ee][Cc][Rr][Ee][Tt])[A-Za-z_.]*[[:space:]]*[:=][[:space:]]*"?[^][$"[:space:]]'
for f in compose.yml compose.observability.yml conf/client-admin.properties bootstrap/entrypoint.sh bootstrap/init.sh .env.example; do
  rd "$k/$f"; nocomment "$REPLY"
  while IFS= read -r l; do l="${l//\$\{[^\}]*\}/\$REF}"; [[ $l =~ $secretre ]] && fail SECRET "$f: literal secret value: ${l:0:80}"; done <<<"$REPLY"
done
rd "$k/.gitignore"; gi="$REPLY"
for g in '.env' 'tls/' 'secrets/*' 'observability/jmx/*.jar'; do
  [[ $NL$gi$NL == *"$NL$g$NL"* ]] || fail GITIGNORE "kafka/.gitignore lacks '$g'"
  [[ $NL$gi$NL == *"$NL!$g$NL"* ]] && fail GITIGNORE "kafka/.gitignore re-includes '$g' with a ! line"
done

# ---- TLS generation
rd "$k/bootstrap/init.sh"; nocomment "$REPLY"; init="$REPLY"   # comment lines are not what runs
tmp="$init"; rsan=0; rsare='rsa:([0-9]+)'
while [[ $tmp =~ $rsare ]]; do rsan=$((rsan + 1)); ((BASH_REMATCH[1] >= 3072)) || fail TLS-INIT "init.sh: RSA key of ${BASH_REMATCH[1]} bits (need >= 3072)"; tmp="${tmp#*"${BASH_REMATCH[0]}"}"; done
((rsan)) || fail TLS-INIT "init.sh: no RSA key generation (rsa:<bits>)"
[[ $init =~ (^|$NL)umask[[:space:]]+077 ]] || fail TLS-INIT "init.sh: no umask 077 (secrets and keys would be group/world readable)"
[[ $init =~ -sha256 ]] || fail TLS-INIT "init.sh: no -sha256"
[[ $init =~ -(sha1|md5) ]] && fail TLS-INIT "init.sh: weak digest"

# ---- observability parity
rd "$k/observability/required-metrics.txt"; req="$REPLY"
rd "$k/observability/jmx/jmx-exporter.yml"; yl "$REPLY"; jmxn=""; for ((i = 0; i < ${#YT[@]}; i++)); do jmxn+="${YT[i]}$NL"; done   # structure only: comments and block-scalar bodies are not rules
reqnames=" "
while IFS= read -r l; do
  [[ -z $l || $l =~ ^# ]] && continue
  if [[ $l =~ ^(jmx|exporter)[[:space:]]+(kafka_[a-z0-9_]+)$ ]]; then
    src="${BASH_REMATCH[1]}"; nm="${BASH_REMATCH[2]}"; reqnames+="$nm "
    if [[ $src == jmx ]]; then re="(^|$NL)[[:space:]-]*name:[[:space:]]*[\"']?${nm}[\"']?[[:space:]]*($NL|$)"; [[ $jmxn =~ $re ]] || fail PARITY "$nm has no rule in jmx-exporter.yml"; fi
  else fail PARITY "bad line in required-metrics.txt: $l"; fi
done <<<"$req"
rd "$k/observability/alerts/kafka.rules.yml"; rules="$REPLY"
rd "$k/observability/RUNBOOK.md"; rb="$REPLY"
tmp="$rules"; am_seen=" "
while [[ $tmp =~ (kafka_[a-z0-9_]+) ]]; do
  m="${BASH_REMATCH[1]}"
  if [[ $am_seen != *" $m "* ]]; then am_seen+="$m "; [[ $reqnames == *" $m "* ]] || fail ALERT-METRIC "alert rules use $m, not in required-metrics.txt"; fi
  tmp="${tmp#*"$m"}"   # cut through the first occurrence (a whole-text ${tmp//$m/} is quadratic on bash 3.2); each distinct metric is judged once
done
# RUNBOOK.md headings: a `## Name` inside a code fence (CommonMark: same char, at least as long) or an HTML comment is text, not a heading
heads="|"; fence=""; fl=0; hc=0; bt='`'; fre="^ {0,3}(${bt}{3,}|~{3,})"
while IFS= read -r l; do
  if ((hc)); then [[ $l == *"-->"* ]] && hc=0; continue; fi
  if [[ -n $fence ]]; then
    [[ $l =~ $fre ]] && [[ ${BASH_REMATCH[1]:0:1} == "$fence" ]] && ((${#BASH_REMATCH[1]} >= fl)) && [[ ${l#"${BASH_REMATCH[0]}"} =~ ^[[:space:]${fence}]*$ ]] && fence=""
    continue
  fi
  if [[ $l =~ $fre ]]; then fence="${BASH_REMATCH[1]:0:1}"; fl=${#BASH_REMATCH[1]}; continue; fi
  if [[ $l =~ ^[[:space:]]*\<!-- ]]; then [[ ${l#*"<!--"} == *"-->"* ]] || hc=1; continue; fi
  [[ $l =~ ^\ {0,3}\#\#[[:space:]]+(.*[^[:space:]])[[:space:]]*$ ]] && heads+="${BASH_REMATCH[1]}|"
done <<<"$rb"
# rules file: one item per `- ` of a `rules:` list (the `alert:` key may be any key of the item); a runbook_url counts only as a
# live key inside THAT item's own `annotations:`; severity is read from `labels:` (block or flow)
TIERS=" "; FIRED_SEV=" "   # SEV[alert] = every severity a rule of that name carries, as |sev|
rb_seen=" "; rb_name=""; rb_cnt=0; rb_val=""; rb_sev=""; rb_bad=""
rb_end() {
  [[ -n $rb_name ]] || return 0
  [[ $rb_seen == *" $rb_name "* ]] || rb_seen+="$rb_name "
  if [[ -n $rb_sev ]]; then kvadd_ "E$rb_name" "|$rb_sev|"; TIERS+="$rb_name|$rb_sev "; fi
  ((rb_cnt == 1)) || fail ALERT-RUNBOOK "alert $rb_name has $rb_cnt runbook_url annotations in its own block, need exactly 1"
  ((rb_cnt == 0)) || [[ -z $rb_bad && $rb_val == "RUNBOOK.md#$rb_name" ]] || fail ALERT-RUNBOOK "alert $rb_name: runbook_url is ${rb_bad:-$rb_val}, need \"RUNBOOK.md#$rb_name\""
  [[ $heads == *"|$rb_name|"* ]] || fail ALERT-RUNBOOK "alert $rb_name has no '## $rb_name' in RUNBOOK.md"
  rb_name=""; rb_cnt=0; rb_val=""; rb_sev=""; rb_bad=""
}
rb_url() { rb_cnt=$((rb_cnt + 1)); unq "$1"; if ((rb_cnt == 1)); then rb_val="$REPLY"; else rb_bad="$rb_val and $REPLY"; fi; }
yl "$rules"
inr=0; iind=-1; kc=0; ann=-1; lab=-1
for ((i = 0; i < ${#YT[@]}; i++)); do
  ind=${YI[i]}; lt="${YT[i]}"
  if ((inr && iind >= 0)) && { ((ind < iind)) || { ((ind == iind)) && [[ $lt != -* ]]; }; }; then rb_end; inr=0; iind=-1; fi
  if [[ $lt == "rules:" ]]; then rb_end; inr=1; iind=-1; ann=-1; lab=-1; continue; fi
  ((inr)) || continue
  if ((iind < 0)); then [[ $lt == -* ]] || continue; iind=$ind; fi
  if ((ind == iind)) && [[ $lt == -* ]]; then
    rb_end; ann=-1; lab=-1
    lk="${lt#-}"; lk="${lk#"${lk%%[![:space:]]*}"}"; kc=$((ind + ${#lt} - ${#lk})); lt="$lk"; ind=$kc
  fi
  ((ann >= 0 && ind <= ann)) && ann=-1
  ((lab >= 0 && ind <= lab)) && lab=-1
  if ((ind == kc)); then
    if [[ $lt =~ ^alert:[[:space:]]*(.+)$ ]]; then unq "${BASH_REMATCH[1]}"; [[ $REPLY =~ ^[A-Za-z0-9_]+$ ]] && rb_name="$REPLY"
    elif [[ $lt == "annotations:" ]]; then ann=$ind
    elif [[ $lt == "labels:" ]]; then lab=$ind
    elif [[ $lt =~ ^labels:[[:space:]]*\{(.*)\}$ ]]; then [[ ${BASH_REMATCH[1]} =~ severity:[[:space:]]*([^,}[:space:]]+) ]] && { unq "${BASH_REMATCH[1]}"; rb_sev="$REPLY"; }
    elif [[ $lt =~ ^annotations:[[:space:]]*\{(.*)\}$ ]]; then
      t="${BASH_REMATCH[1]}"; ure='runbook_url:[[:space:]]*("[^"]*"|'"'[^']*'"'|[^,}[:space:]]+)'
      while [[ $t =~ $ure ]]; do rb_url "${BASH_REMATCH[1]}"; t="${t#*"${BASH_REMATCH[0]}"}"; done
    fi
  elif ((ann >= 0 && ind > ann)) && [[ $lt =~ ^runbook_url:[[:space:]]*(.+)$ ]]; then rb_url "${BASH_REMATCH[1]}"
  elif ((lab >= 0 && ind > lab)) && [[ $lt =~ ^severity:[[:space:]]*(.+)$ ]]; then unq "${BASH_REMATCH[1]}"; rb_sev="$REPLY"
  fi
done
rb_end
# test file: per `alert_rule_test:` item, keys in any order. exp_alerts classification (the pinned rule tool reads an omitted key,
# a bare key, null and ~ exactly like `[]`, so the module wants the case STATED): `[]` / `[ ]` (comment cut first) = QUIET;
# a non-empty flow list or a block list under the key (also `exp_alerts: # c`) = FIRING; anything else = UNDECLARED, one finding per alert.
# A firing ENTRY must carry exp_labels with the rule's own severity (else the case cannot match the alert the rule raises) and
# exactly one exp_annotations runbook_url "RUNBOOK.md#<Alert>".
rt_file="kafka.rules.test.yml"
ta_fired=" "; ta_quiet=" "
ta_judge() { # ta_judge <alert> <has-labels> <severity> <runbook count> <runbook value> <bad-values>
  local a="$1" sv; kvget_ "E$1"; sv="$REPLY"
  if [[ -n $sv ]]; then   # a rule carrying a severity label: the entry must carry exp_labels with one of the rule's severities
    [[ $2 == 1 ]] || fail ALERT-RUNBOOK "$rt_file: a firing exp_alerts entry of $a has no exp_labels (it cannot match the alert the rule raises)"
    if [[ $2 == 1 ]]; then unq "$3"; [[ $sv == *"|$REPLY|"* ]] && FIRED_SEV+="$a|$REPLY " || fail ALERT-RUNBOOK "$rt_file: a firing exp_alerts entry of $a has exp_labels severity '${REPLY:-none}', the rules' are $sv"; fi
  fi
  unq "$5"
  (($4 == 1)) && [[ -z $6 && $REPLY == "RUNBOOK.md#$a" ]] || fail ALERT-RUNBOOK "$rt_file: a firing exp_alerts entry of $a needs exactly one exp_annotations runbook_url \"RUNBOOK.md#$a\" (has $4: ${6:-$5})"
}
ta_item() { # ta_item <first> <end> <item indent>: one alert_rule_test item = lines [first, end)
  local s=$1 e=$2 ii=$3 j ind lt lk kc name="" nd=0 cls="" rest expj=-1 q ei ek ent=0 hl=0 sv="" rc=0 rv="" bad="" sect="" sind=-1 t ure
  lt="${YT[s]}"; lk="${lt#-}"; lk="${lk#"${lk%%[![:space:]]*}"}"; kc=$((ii + ${#lt} - ${#lk}))
  for ((j = s; j < e; j++)); do
    ind=${YI[j]}; lt="${YT[j]}"; ((j == s)) && { lt="$lk"; ind=$kc; }
    ((ind == kc)) || continue
    if [[ $lt =~ ^alertname:[[:space:]]*(.+)$ ]]; then unq "${BASH_REMATCH[1]}"; name="$REPLY"; fi
    if [[ $lt =~ ^exp_alerts:(.*)$ ]]; then
      nd=$((nd + 1)); expj=$j; rest="${BASH_REMATCH[1]}"; rest="${rest#"${rest%%[![:space:]]*}"}"
      if [[ $rest =~ ^\[[[:space:]]*\]$ ]]; then cls=quiet
      elif [[ $rest == \[* ]]; then cls=flow
      elif [[ -z $rest ]] && ((j + 1 < e)) && [[ ${YT[j + 1]} == -* ]] && ((YI[j + 1] >= kc)); then cls=block
      else cls=undecl; fi
    fi
  done
  [[ -n $name ]] || { fail ALERT-RUNBOOK "$rt_file: an alert_rule_test item has no alertname (line ${YT[s]:0:40})"; return 0; }
  ((nd <= 1)) || fail ALERT-RUNBOOK "$rt_file: the alert_rule_test for $name declares exp_alerts $nd times in one case"
  case $cls in
    quiet) ta_quiet+="$name " ;;
    ""|undecl) kvget_ "U$name"; kvset_ "U$name" $((${REPLY:-0} + 1)) ;;
    flow)
      ta_fired+="$name "; t="$rest"
      for ((q = expj + 1; q < e && YI[q] > kc; q++)); do t+=" ${YT[q]}"; done
      ent=0
      while [[ $t =~ exp_labels:[[:space:]]*\{([^}]*)\} ]]; do
        ent=$((ent + 1)); t="${t#*"${BASH_REMATCH[0]}"}"
        if [[ ${BASH_REMATCH[1]} =~ severity:[[:space:]]*([^,}[:space:]]+) ]]; then unq "${BASH_REMATCH[1]}"; sv="$REPLY"; else sv=""; fi
        kvget_ "E$name"; sev_n="$REPLY"; [[ -z $sev_n ]] || { [[ $sev_n == *"|$sv|"* ]] && FIRED_SEV+="$name|$sv " || fail ALERT-RUNBOOK "$rt_file: a firing exp_alerts entry of $name has exp_labels severity '${sv:-none}', the rules' are $sev_n"; }
      done
      kvget_ "E$name"; ((ent)) || [[ -z $REPLY ]] || fail ALERT-RUNBOOK "$rt_file: the flow exp_alerts of $name has no entry with exp_labels (it cannot match the alert the rule raises)"
      t="$rest"; for ((q = expj + 1; q < e && YI[q] > kc; q++)); do t+=" ${YT[q]}"; done
      ure='runbook_url:[[:space:]]*("[^"]*"|'"'[^']*'"'|[^,}[:space:]]+)'
      while [[ $t =~ $ure ]]; do
        rc=$((rc + 1)); t="${t#*"${BASH_REMATCH[0]}"}"; unq "${BASH_REMATCH[1]}"
        [[ $REPLY == "RUNBOOK.md#$name" ]] || bad="$REPLY"
      done
      ((rc >= 1 && (ent == 0 || rc == ent))) && [[ -z $bad ]] || fail ALERT-RUNBOOK "$rt_file: a firing exp_alerts entry of $name needs exactly one exp_annotations runbook_url \"RUNBOOK.md#$name\" per entry (has $rc for $ent entries${bad:+: $bad})" ;;
    block)
      ta_fired+="$name "; ei=${YI[expj + 1]}; ent=0
      for ((q = expj + 1; q <= e; q++)); do
        if ((q < e)); then ind=${YI[q]}; lt="${YT[q]}"; else ind=-1; lt=""; fi
        if ((q == e || ind < ei)) || { ((ind == ei)) && [[ $lt != -* ]]; }; then
          ((ent)) && ta_judge "$name" "$hl" "$sv" "$rc" "$rv" "$bad"
          break
        fi
        if ((ind == ei)) && [[ $lt == -* ]]; then
          ((ent)) && ta_judge "$name" "$hl" "$sv" "$rc" "$rv" "$bad"
          ent=1; hl=0; sv=""; rc=0; rv=""; bad=""; sect=""; sind=-1
          lk="${lt#-}"; lk="${lk#"${lk%%[![:space:]]*}"}"; ek=$((ind + ${#lt} - ${#lk})); lt="$lk"; ind=$ek
        fi
        ((sind >= 0 && ind <= sind)) && { sect=""; sind=-1; }
        if ((ind == ek)); then
          if [[ $lt == "exp_labels:" ]]; then hl=1; sect=labels; sind=$ind
          elif [[ $lt =~ ^exp_labels:[[:space:]]*\{(.*)\}$ ]]; then hl=1; [[ ${BASH_REMATCH[1]} =~ severity:[[:space:]]*([^,}[:space:]]+) ]] && sv="${BASH_REMATCH[1]}"
          elif [[ $lt == "exp_annotations:" ]]; then sect=ann; sind=$ind
          elif [[ $lt =~ ^exp_annotations:[[:space:]]*\{(.*)\}$ ]]; then
            t="${BASH_REMATCH[1]}"; ure='runbook_url:[[:space:]]*("[^"]*"|'"'[^']*'"'|[^,}[:space:]]+)'
            while [[ $t =~ $ure ]]; do rc=$((rc + 1)); t="${t#*"${BASH_REMATCH[0]}"}"; if ((rc == 1)); then rv="${BASH_REMATCH[1]}"; else bad="$rv and ${BASH_REMATCH[1]}"; fi; done
          fi
        elif [[ $sect == labels && $lt =~ ^severity:[[:space:]]*(.+)$ ]]; then sv="${BASH_REMATCH[1]}"
        elif [[ $sect == ann && $lt =~ ^runbook_url:[[:space:]]*(.+)$ ]]; then rc=$((rc + 1)); if ((rc == 1)); then rv="${BASH_REMATCH[1]}"; else bad="$rv and ${BASH_REMATCH[1]}"; fi
        fi
      done ;;
  esac
}
rd "$k/observability/alerts/kafka.rules.test.yml"; yl "$REPLY"
n=${#YT[@]}; i=0
while ((i < n)); do
  if [[ ${YT[i]} == "alert_rule_test:" ]] && ((i + 1 < n)) && [[ ${YT[i + 1]} == -* ]]; then
    ii=${YI[i + 1]}; s=-1
    for ((k2 = i + 1; k2 <= n; k2++)); do
      stop=0; start=0
      if ((k2 == n)); then stop=1
      elif ((YI[k2] < ii)) || { ((YI[k2] == ii)) && [[ ${YT[k2]} != -* ]]; }; then stop=1
      elif ((YI[k2] == ii)); then start=1; fi
      if ((start || stop)); then ((s >= 0)) && ta_item "$s" "$k2" "$ii"; s=$k2; fi
      ((stop)) && break
    done
    i=$k2
  else i=$((i + 1)); fi
done
for ((ui = 0; ui < ${#kvk[@]}; ui++)); do [[ ${kvk[ui]} == U* ]] || continue; a="${kvk[ui]#U}"; fail ALERT-RUNBOOK "$rt_file: ${kvv[ui]} alert_rule_test case(s) for $a have no exp_alerts: add \`exp_alerts: []\` (a quiet case) or \`exp_alerts:\` with the list of expected alerts (a firing case)"; done
for a in $rb_seen; do [[ $ta_fired == *" $a "* ]] || fail ALERT-RUNBOOK "kafka.rules.test.yml has no firing case carrying runbook_url for alert $a"; done
for t in $TIERS; do a="${t%%|*}"; [[ $ta_fired == *" $a "* && $FIRED_SEV != *" $t "* ]] && fail ALERT-RUNBOOK "$rt_file: alert $a has a rule with severity ${t#*|} but no firing case carrying that severity (one per tier)"; done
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
    cutc "$l"; l="$REPLY"   # a flag named in a trailing comment is not passed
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
# the gates must be RECIPE lines of the check-fast target (a name in a comment, or in another target, runs nothing in check-fast)
mk_recipe() { # mk_recipe <target>: REPLY = its recipe lines (tab-indented, plus every line after one ending in a backslash), comments cut
  local l want="$1" on=0 cont=0 out=""
  while IFS= read -r l; do
    if ((cont)); then cutc "$l"; out+="$REPLY$NL"; [[ $l == *\\ ]] || cont=0; continue; fi
    if [[ $l =~ ^([A-Za-z0-9_.-]+):([^=]|$) ]]; then [[ ${BASH_REMATCH[1]} == "$want" ]] && on=1 || on=0; continue; fi
    ((on)) || continue
    [[ $l =~ ^[[:space:]]*# ]] && continue
    [[ -z ${l//[[:space:]]/} ]] && continue
    [[ $l =~ ^$'\t' ]] || { on=0; continue; }
    cutc "$l"; out+="$REPLY$NL"; [[ $l == *\\ ]] && cont=1
  done <<<"$mk"
  REPLY="$out"
}
mk_recipe check-fast; cf="$REPLY"
cfl=""   # every `check-fast:` line adds prerequisites (GNU make merges them); a trailing comment is cut; `check-fast::` and a target-specific variable line (`check-fast: VAR = x`) are not prerequisite lines
while IFS= read -r l; do
  [[ $l =~ ^check-fast:([^:=]|$) ]] || continue
  cutc "${l#check-fast:}"; [[ $REPLY == *=* ]] || cfl+=" ${REPLY//|/ }"   # an order-only `|` is dropped as a token: those targets run too
done <<<"$mk"
# ONE level of prerequisite targets, and of a simple variable used as a whole word (`check-fast: $(GATES)` with `GATES = a b`). This is not a make
# implementation: anything else with a `$` or `%` (a function call, a pattern, a second variable level, an unset variable) gives ONE finding, never a
# pass and never an avalanche of missing-gate findings.
unfollowed=""
for p in $cfl; do
  [[ $p == check-fast || $p == .PHONY ]] && continue
  words="$p"
  if [[ $p =~ ^\$[\(\{]([A-Za-z0-9_]+)[\)\}]$ ]]; then
    vn="${BASH_REMATCH[1]}"; words=""; vre="^${vn}[[:space:]]*[:+?]?=(.*)$"
    while IFS= read -r l; do [[ $l =~ $vre ]] && { cutc "${BASH_REMATCH[1]}"; words+=" $REPLY"; }; done <<<"$mk"
    [[ -n ${words// /} ]] || unfollowed+=" $p"
  fi
  for q in $words; do
    if [[ $q == *[\$%]* ]]; then unfollowed+=" $q"; continue; fi
    mk_recipe "$q"; cf+="$REPLY"
  done
done
if [[ -n $unfollowed ]]; then fail CI-WIRED "Makefile: the check does not follow${unfollowed}; name the gate targets directly on a check-fast: line"
else
for g in 'kafka-check.sh' 'kafka-py.sh check' 'check rules' 'test rules' 'lint' 'format' 'config -q'; do
  [[ $cf == *"$g"* ]] || fail CI-WIRED "Makefile's check-fast recipe never runs '$g'"
done
fi

# ---- verify stays under the two-minute CI budget: the live run is its own target (`make live`), never part of `verify`
mk_recipe verify; vr="$REPLY"
vl=""   # the prerequisite words of every `verify:` line (a live lane smuggled in as a prerequisite runs on every CI leg)
while IFS= read -r l; do [[ $l =~ ^verify:([^:=]|$) ]] && { cutc "${l#verify:}"; vl+=" $REPLY"; }; done <<<"$mk"
if [[ $vr == *kafka-live* || $vl == *live* ]]; then fail VERIFY-LIVE "Makefile: verify runs the live lane (kafka-live.sh): it takes minutes and the CI leg asks verify; keep it in its own \`live\` target"; fi
mk_recipe live
[[ $REPLY == *kafka-live.sh* ]] || fail VERIFY-LIVE "Makefile: no \`live\` target runs scripts/kafka-live.sh: the live lane must stay one explicit command"

if ((fails)); then echo "kafka-check: FAIL $fails"; exit 1; fi
echo "kafka-check: ok"
