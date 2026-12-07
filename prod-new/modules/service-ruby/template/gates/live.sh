#!/usr/bin/env bash
# live.sh: NOT in the hermetic selftest (docker). Builds the runtime image from image.lock, runs it
# non-root with a read-only root FS, and proves: /healthz, /readyz, a write, /metrics, then SIGTERM
# drains (readyz 503 first) and the process exits 0. Removes exactly its own container and image.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tag="svc-ruby-live:$$"; name="svc-ruby-live-$$"
cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; docker rmi "$tag" >/dev/null 2>&1 || true; }
trap cleanup EXIT
lock() { sed -n "s/^$1=//p" "$unit/image.lock"; }
docker build -q -t "$tag" --build-arg RUBY_BUILD_IMAGE="$(lock RUBY_BUILD_IMAGE)" --build-arg RUBY_IMAGE="$(lock RUBY_IMAGE)" "$unit" >/dev/null
echo "image size: $(docker image inspect "$tag" --format '{{.Size}}') bytes"
token="live-token-0123456789abcdef"
docker run -d --name "$name" --cpus 1 --memory 512m --pids-limit 200 --read-only --tmpfs /tmp:mode=1777,size=64m \
  --cap-drop ALL --security-opt no-new-privileges -e SVC_WRITE_TOKEN="$token" -e SVC_DRAIN_DELAY=3 "$tag" >/dev/null
# the container is probed from inside (no published port): a Ruby one-liner as the image's own user
probe() { docker exec "$name" ruby -rnet/http -rjson -e "$1"; }
for _ in $(seq 1 40); do
  if probe 'exit(Net::HTTP.get_response(URI("http://127.0.0.1:8080/healthz")).code == "200" ? 0 : 1)' 2>/dev/null; then break; fi
  sleep 0.5
done
echo "uid: $(docker exec "$name" id -u)"; [ "$(docker exec "$name" id -u)" != 0 ] || { echo "live: runs as root" >&2; exit 1; }
echo "yjit: $(probe 'puts RubyVM::YJIT.enabled?')"
probe 'puts "healthz=" + Net::HTTP.get_response(URI("http://127.0.0.1:8080/healthz")).code; puts "readyz=" + Net::HTTP.get_response(URI("http://127.0.0.1:8080/readyz")).code'
probe '
req = Net::HTTP::Post.new("/v1/deposit", "Authorization" => "Bearer '"$token"'")
req.body = %({"id":"live1","amount":"12.34"})
res = Net::HTTP.start("127.0.0.1", 8080) { |h| h.request(req) }
puts "deposit=#{res.code} #{res.body}"
puts Net::HTTP.get(URI("http://127.0.0.1:8080/metrics")).lines.grep(/svc_/).first(4)'
docker kill --signal TERM "$name" >/dev/null
sleep 1
ready="$(probe 'puts Net::HTTP.get_response(URI("http://127.0.0.1:8080/readyz")).code' 2>/dev/null || echo gone)"
echo "readyz after SIGTERM (during drain): $ready"
[ "$ready" = 503 ] || { echo "live: readiness did not flip first" >&2; exit 1; }
code="$(docker wait "$name")"
echo "exit code: $code"
docker logs "$name" 2>&1 | grep -E '"msg":"(listening|draining|stopped)"' | cut -c1-160
[ "$code" = 0 ] || { echo "live: unclean exit" >&2; exit 1; }
echo "live: ok"
