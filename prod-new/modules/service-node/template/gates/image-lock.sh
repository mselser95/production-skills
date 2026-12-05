#!/usr/bin/env bash
# Sourced by in-node.sh and audit.sh. image_ref <unit> <KEY> prints the image reference of KEY from
# image.lock after validating it: image.lock is DATA, never sourced or evaluated, and a reference that is
# not `name@sha256:<64 hex>` (no spaces, no shell metacharacters) exits 2 before anything uses it.
image_ref() {
  local line value
  line="$(grep -E "^$2=" "$1/image.lock" || true)"
  if [ "$(printf '%s\n' "$line" | grep -c .)" != 1 ]; then echo "image-lock: $2 must appear exactly once in image.lock" >&2; exit 2; fi
  value="${line#*=}"
  if ! [[ $value =~ ^[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}$ ]]; then
    echo "image-lock: $2 is not a digest-pinned image reference" >&2; exit 2
  fi
  printf '%s\n' "$value"
}
