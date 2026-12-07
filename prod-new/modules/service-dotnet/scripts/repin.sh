#!/usr/bin/env bash
# repin.sh: module maintainers' helper. Recompute the pin table after editing a pinned template file, then keep the
# two copies of the check byte-identical (scripts/service-dotnet-check.sh is the source, template/gates/unit-check.sh
# the shipped copy). Prints every pin that moved.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cp "$here/scripts/service-dotnet-check.sh" "$here/template/gates/unit-check.sh"
bash "$here/template/gates/unit-check.sh" --repin "$here/template"
cp "$here/template/gates/unit-check.sh" "$here/scripts/service-dotnet-check.sh"
