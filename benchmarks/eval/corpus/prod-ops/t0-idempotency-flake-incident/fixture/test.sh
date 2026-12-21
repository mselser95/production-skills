#!/bin/sh
cd "$(dirname "$0")" && exec python3 -B -m unittest -q verification.invariants.test_idempotency
