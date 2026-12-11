#!/usr/bin/env bash
# No extra history needed: the fixture commit is the state to sweep. A tag only.
set -eu
git tag last-green
