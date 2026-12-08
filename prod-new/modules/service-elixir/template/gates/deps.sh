#!/bin/sh
# deps.sh: the ONLY online step before check-fast, run INSIDE the toolchain image by `make deps`. Installs Hex and rebar3
# against the pins of image.lock (gates/install-tools.sh), fetches every locked package (Hex checks each one against the
# outer checksum in mix.lock) and compiles the dependencies for the dev and test environments, so check-fast can run with
# the network cut. It runs no contributor test.
set -eu
sh gates/install-tools.sh
mix deps.get
for env in dev test; do MIX_ENV="$env" mix deps.compile; done
