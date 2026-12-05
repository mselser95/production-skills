#!/usr/bin/env bash
# kafka-py.sh - run scripts/kafka_topics.py (needs PyYAML) from the repo root: host python3 when it has PyYAML,
# else a throwaway container of the CI image. Paths in "$@" are relative to the repo root.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
if python3 -I -c 'import yaml' 2>/dev/null; then exec python3 -I -B scripts/kafka_topics.py "$@"; fi
exec docker run --rm -i --init --cpus 1 --memory 256m --pids-limit 200 --user 1000:1000 \
  -v "$root":/m:ro -w /m "${KAFKA_CI_IMAGE:-ps-ci:26.04}" python3 -I -B scripts/kafka_topics.py "$@"
