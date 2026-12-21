#!/usr/bin/env bash
# sqs-verify.sh - run the REAL linters over the module in pinned containers (needs docker; pip install
# needs the network once, every lint run then has --network none).
#   promtool check rules / test rules, yace verify-config, queues.yaml against queues.schema.json
#   (jsonschema), IAM templates through parliament (offline). Output: `ok <step>` / `FAIL <step>`, last line
#   `sqs-verify: N FAIL`. Containers are named sqsv-*, run --rm --init --cpus 1 --pids-limit 800 under timeout.
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"; s="$here/../sqs"
lock="$s/image.lock"
val() { sed -n "s/^$1 = //p" "$lock" | head -1; }
ref() { echo "$(val "$1.image"):$(val "$1.tag")@$(val "$1.digest")"; }
scratch="$(mktemp -d "${TMPDIR:-/tmp}/sqsv.XXXXXX")"; trap 'rm -rf "$scratch"' EXIT
fails=0
step() { local n="$1"; shift; if "$@" >"$scratch/out" 2>&1; then echo "ok $n"; else echo "FAIL $n"; tail -n 15 "$scratch/out"; fails=$((fails + 1)); fi; }
run() { local n="$1"; shift; timeout "${SQSV_TIMEOUT:-80}" docker run --rm --init --name "sqsv-$n-$$" --cpus 1 --memory 1g --pids-limit 800 --user "$(id -u):$(id -g)" "$@"; }

prom="$(ref promtool)"; yace="$(ref yace)"; py="$(ref python)"
step promtool-check run pc --entrypoint promtool -v "$s/observability/alerts:/r:ro" "$prom" check rules /r/sqs.rules.yml
step promtool-test run pt --entrypoint promtool -v "$s/observability/alerts:/r:ro" "$prom" test rules /r/sqs.rules.test.yml
step yace-config run yc -v "$s/observability/yace.yml:/y.yml:ro" "$yace" verify-config --config.file=/y.yml

# lint deps: install once (network), then lint with no network
mkdir -p "$scratch/lib" "$scratch/in"
SQSV_TIMEOUT=300 step pip-install run pip -u "$(id -u):$(id -g)" -e HOME=/tmp -v "$scratch/lib:/lib2" -v "$s/requirements-lint.txt:/req.txt:ro" "$py" pip install --quiet --no-cache-dir --target /lib2 -r /req.txt
arn='arn:aws:sqs:us-east-1:123456789012:orders'
for f in "$s"/policies/*.tmpl.json; do
  sed -e "s|\${QUEUE_ARN}|$arn|g" -e 's|\${PRODUCER_ROLE_ARN}|arn:aws:iam::123456789012:role/producer|g' \
      -e 's|\${CONSUMER_ROLE_ARN}|arn:aws:iam::123456789012:role/consumer|g' "$f" >"$scratch/in/$(basename "$f" .tmpl.json).json"
done
python3 -I - "$s" >"$scratch/in/queues.json" <<'PY'
import json, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1] + "/../scripts")
import importlib.util
sp = importlib.util.spec_from_file_location("g", sys.argv[1] + "/../scripts/gen-sqs.py"); g = importlib.util.module_from_spec(sp); sp.loader.exec_module(g)
print(json.dumps({"queues": g.parse(open(sys.argv[1] + "/queues.yaml").read())}))
PY
step schema run js -u "$(id -u):$(id -g)" --network none -e PYTHONPATH=/lib2 -v "$scratch/lib:/lib2:ro" -v "$scratch/in:/in:ro" -v "$s/queues.schema.json:/schema.json:ro" "$py" python -I -c 'import json,sys;sys.path.insert(0,"/lib2");import jsonschema;jsonschema.validate(json.load(open("/in/queues.json")),json.load(open("/schema.json")));print("schema ok")'
for p in queue-policy iam-producer iam-consumer; do
  step "parliament-$p" run "par-$p" -t -u "$(id -u):$(id -g)" --network none -e PYTHONPATH=/lib2 -v "$scratch/lib:/lib2:ro" -v "$scratch/in:/in:ro" "$py" python -I -c 'import sys;sys.path.insert(0,"/lib2");from parliament.cli import main;raise SystemExit(main(["parliament","--file","/in/'"$p"'.json"]))'
done
echo "sqs-verify: $fails FAIL"; [[ $fails -eq 0 ]]
