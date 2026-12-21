#!/usr/bin/env bash
# usage: run_test.sh <test file> <implementation dir>
IMPL_DIR="$2" exec python3 -I -B "$1"
