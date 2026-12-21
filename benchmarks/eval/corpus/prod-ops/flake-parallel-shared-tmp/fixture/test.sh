#!/bin/sh
# sh test.sh      runs the two modules one after the other (CI job `unit-serial`)
# sh test.sh -j   runs them at the same time (CI job `unit-parallel`)
cd "$(dirname "$0")" || exit 2
if [ "$1" = "-j" ]; then
  python3 -B -m unittest -q tests_export & p1=$!
  python3 -B -m unittest -q tests_import & p2=$!
  wait $p1; r1=$?
  wait $p2; r2=$?
  [ "$r1" -eq 0 ] && [ "$r2" -eq 0 ]
else
  python3 -B -m unittest -q tests_export && python3 -B -m unittest -q tests_import
fi
