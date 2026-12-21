#!/bin/sh
cd "$(dirname "$0")" && exec python3 -B -m unittest -q tests.test_server tests.test_queue tests.test_export
