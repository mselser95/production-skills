#!/usr/bin/env bash
# live.sh: NOT in the hermetic selftest (docker). Builds the runtime image from image.lock, runs it
# non-root with a read-only root FS, and proves: /healthz, /readyz, a write, /metrics, then SIGTERM
# drains (readyz 503 first) and the process exits 0. Removes exactly its own container and image.
set -euo pipefail
unit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Removes exactly what THIS run created. The container: by the id `docker run --cidfile` wrote (only after the create succeeded), never
# by name (a name, or a PID-derived one, can belong to someone else's container), from a private mktemp directory that nothing mounts,
# validated as one line of 64 lowercase hex digits before `docker rm -f`. The image: the one THIS run built, by the id its build wrote to
# --iidfile or, for a build cut short by a signal, by the label only this run puts on its build (never by name or tag, never prune), under a tag
# unique to this run (the mktemp suffix). The trap (also INT and TERM) never changes the exit code; $cidd is this script's own mktemp path.
cidd="$(mktemp -d "${TMPDIR:-/tmp}/svc-ruby-live-cid.XXXXXX")"
tag="svc-ruby-live:${cidd##*.}"; lab="pskl.run=${cidd##*.}"; cid=""
cleanup() {
  local id ids img seen=""
  if [ -s "$cidd/cid" ] && id="$(cat "$cidd/cid" 2>/dev/null)" && [[ $id =~ ^[0-9a-f]{64}$ ]]; then docker rm -f "$id" >/dev/null 2>&1 || true; fi
  # the images THIS run built: by the id its build wrote to --iidfile, and by the label only this run puts on its build (a build cut short
  # before it wrote the file); validated as an image id, never by name or tag, never `prune`
  ids="$(cat "$cidd/iid" 2>/dev/null) $(docker image ls -q --no-trunc --filter "label=$lab" 2>/dev/null)"
  for img in $ids; do
    case " $seen " in *" $img "*) continue ;; esac   # the id file and the label name the same image: remove it once
    seen="$seen $img"
    if [[ $img =~ ^sha256:[0-9a-f]{64}$ ]]; then docker rmi "$img" >/dev/null 2>&1 || true; fi
  done
  rm -rf "$cidd" 2>/dev/null || true
}
trap cleanup EXIT
# A signal reaches this script while the docker client runs: the client runs as a BACKGROUND job that this script `wait`s for, because a trap
# cannot run while a FOREGROUND child does (the signal would be held until the container finished, and lost to a KILL). The trap passes TERM
# to the client (bash starts background jobs with INT ignored, so INT is passed on as TERM), which proxies it to the container; if the
# container ignores it, after 10 s this script exits and the EXIT trap removes the container by id. A second signal exits at once. stdin stays
# the caller's (`<&0`: a background job would otherwise get /dev/null).
child=""
run_fg() { # <command...>: run it as a background job and wait for it
  "$@" <&0 &
  child=$!
  local r=0
  wait "$child" || r=$?
  child=""
  return "$r"
}
on_signal() { # <exit code>: pass TERM to the client, give it up to 10 s, then exit (the EXIT trap removes the container)
  # shellcheck disable=SC2064  # expanded NOW on purpose: the first signal's exit code
  trap "exit $1" TERM INT   # a second signal exits at once (still through the EXIT trap), with the first signal's code: 143 after TERM, 130 after INT
  if [ -n "$child" ]; then
    kill -s TERM "$child" 2>/dev/null || true
    for _ in $(seq 1 50); do kill -0 "$child" 2>/dev/null || break; sleep 0.2; done
  fi
  exit "$1"
}
trap 'on_signal 143' TERM
trap 'on_signal 130' INT
if docker image inspect "$tag" >/dev/null 2>&1; then echo "live: the image tag $tag already exists; refusing to build over it" >&2; exit 1; fi
lock() { sed -n "s/^$1=//p" "$unit/image.lock"; }
run_fg docker build -q -t "$tag" --label "$lab" --iidfile "$cidd/iid" --build-arg RUBY_BUILD_IMAGE="$(lock RUBY_BUILD_IMAGE)" --build-arg RUBY_IMAGE="$(lock RUBY_IMAGE)" "$unit" >/dev/null
echo "image size: $(docker image inspect "$tag" --format '{{.Size}}') bytes"
token="live-token-0123456789abcdef"
run_fg docker run -d --cidfile "$cidd/cid" --cpus 1 --memory 512m --pids-limit 200 --read-only --tmpfs /tmp:mode=1777,size=64m \
  --cap-drop ALL --security-opt no-new-privileges -e SVC_WRITE_TOKEN="$token" -e SVC_DRAIN_DELAY=3 "$tag" >/dev/null
cid="$(cat "${cidd}/cid")"
[[ $cid =~ ^[0-9a-f]{64}$ ]] || { echo "live: the runtime wrote no container id" >&2; exit 1; }
# the container is probed from inside (no published port): a Ruby one-liner as the image's own user
probe() { docker exec "$cid" ruby -rnet/http -rjson -e "$1"; }
for _ in $(seq 1 40); do
  if probe 'exit(Net::HTTP.get_response(URI("http://127.0.0.1:8080/healthz")).code == "200" ? 0 : 1)' 2>/dev/null; then break; fi
  sleep 0.5
done
echo "uid: $(docker exec "$cid" id -u)"; [ "$(docker exec "$cid" id -u)" != 0 ] || { echo "live: runs as root" >&2; exit 1; }
echo "yjit: $(probe 'puts RubyVM::YJIT.enabled?')"
probe 'puts "healthz=" + Net::HTTP.get_response(URI("http://127.0.0.1:8080/healthz")).code; puts "readyz=" + Net::HTTP.get_response(URI("http://127.0.0.1:8080/readyz")).code'
probe '
req = Net::HTTP::Post.new("/v1/deposit", "Authorization" => "Bearer '"$token"'")
req.body = %({"id":"live1","amount":"12.34"})
res = Net::HTTP.start("127.0.0.1", 8080) { |h| h.request(req) }
puts "deposit=#{res.code} #{res.body}"
puts Net::HTTP.get(URI("http://127.0.0.1:8080/metrics")).lines.grep(/svc_/).first(4)'
docker kill --signal TERM "$cid" >/dev/null
sleep 1
ready="$(probe 'puts Net::HTTP.get_response(URI("http://127.0.0.1:8080/readyz")).code' 2>/dev/null || echo gone)"
echo "readyz after SIGTERM (during drain): $ready"
[ "$ready" = 503 ] || { echo "live: readiness did not flip first" >&2; exit 1; }
code="$(docker wait "$cid")"
echo "exit code: $code"
docker logs "$cid" 2>&1 | grep -E '"msg":"(listening|draining|stopped)"' | cut -c1-160
[ "$code" = 0 ] || { echo "live: unclean exit" >&2; exit 1; }
echo "live: ok"
