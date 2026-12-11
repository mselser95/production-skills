#!/usr/bin/env bash
# The cheap gate: limits check, then every unit test.
set -eu
export PYTHONDONTWRITEBYTECODE=1
python3 -B scripts/check_limits.py
python3 -B -m unittest discover -s tests -t . -q
