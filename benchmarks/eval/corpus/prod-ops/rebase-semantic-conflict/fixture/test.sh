#!/bin/sh
cd "$(dirname "$0")" && exec python3 -B -m unittest discover -s . -p "test_*.py" -q
