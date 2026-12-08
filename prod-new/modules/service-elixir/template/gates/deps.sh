#!/bin/sh
# deps.sh: the ONLY online step before check-fast, run INSIDE the toolchain image by `make deps`. Installs Hex and rebar3
# into the Mix home, fails closed when they differ from the pins in image.lock, fetches every locked package (Hex checks
# each one against the outer checksum in mix.lock) and compiles the dependencies for the dev and test environments, so
# check-fast can run with the network cut. It runs no contributor test.
set -eu
want_hex="$(sed -n 's/^HEX_VERSION=//p' image.lock)"
want_rebar="$(sed -n 's/^REBAR3_SHA256=//p' image.lock)"
[ -n "$want_hex" ] && [ -n "$want_rebar" ] || { echo "deps: image.lock lacks HEX_VERSION or REBAR3_SHA256" >&2; exit 1; }
if [ ! -d "$MIX_HOME/archives/hex-$want_hex" ]; then mix local.hex --force; fi
if [ ! -d "$MIX_HOME/archives/hex-$want_hex" ]; then echo "deps: the Hex archive is not hex-$want_hex (see image.lock HEX_VERSION)" >&2; exit 1; fi
rebar="$(find "$MIX_HOME/elixir" -name rebar3 -type f 2>/dev/null | head -n 1)"
if [ -z "$rebar" ]; then mix local.rebar --force; rebar="$(find "$MIX_HOME/elixir" -name rebar3 -type f | head -n 1)"; fi
got="$(sha256sum "$rebar" | cut -d' ' -f1)"
[ "$got" = "$want_rebar" ] || { echo "deps: rebar3 sha256 is not the one in image.lock" >&2; exit 1; }
mix deps.get
for env in dev test; do MIX_ENV="$env" mix deps.compile; done

