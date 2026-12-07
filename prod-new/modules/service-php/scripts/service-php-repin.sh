#!/usr/bin/env bash
# service-php-repin.sh: module-side repin. Runs the unit's own gates/repin.sh over the template (it rewrites the PINS and
# LOCK tables in template/gates/unit-check.py), then copies that file back to scripts/service-php-check.py so the
# module's check and the shipped copy never differ. In an assembled repository run gates/repin.sh directly.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
t="$here/template"
cp "$here/scripts/service-php-check.py" "$t/gates/unit-check.py"
bash "$t/gates/repin.sh" "$t"
cp "$t/gates/unit-check.py" "$here/scripts/service-php-check.py"
