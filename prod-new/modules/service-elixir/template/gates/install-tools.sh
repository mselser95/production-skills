#!/bin/sh
# install-tools.sh: installs Hex and rebar3 into the Mix home and fails closed when they differ from the pins in
# image.lock (run from the directory that holds image.lock). Used by `make deps` (through gates/deps.sh) and by the
# Dockerfile's build stage, so the release build never runs a rebar3 that was not compared with its checksum: the
# installer only downloads rebar3, nothing executes it before the sha256 below is checked.
set -eu
home="${MIX_HOME:-$HOME/.mix}"
want_hex="$(sed -n 's/^HEX_VERSION=//p' image.lock)"
want_rebar="$(sed -n 's/^REBAR3_SHA256=//p' image.lock)"
[ -n "$want_hex" ] && [ -n "$want_rebar" ] || { echo "install-tools: image.lock lacks HEX_VERSION or REBAR3_SHA256" >&2; exit 1; }
if [ ! -d "$home/archives/hex-$want_hex" ]; then mix local.hex --force; fi
if [ ! -d "$home/archives/hex-$want_hex" ]; then echo "install-tools: the Hex archive is not hex-$want_hex (see image.lock HEX_VERSION)" >&2; exit 1; fi
rebar="$(find "$home/elixir" -name rebar3 -type f 2>/dev/null | head -n 1)"
if [ -z "$rebar" ]; then mix local.rebar --force; rebar="$(find "$home/elixir" -name rebar3 -type f | head -n 1)"; fi
got="$(sha256sum "$rebar" | cut -d' ' -f1)"
[ "$got" = "$want_rebar" ] || { echo "install-tools: rebar3 sha256 is not the one in image.lock" >&2; exit 1; }
echo "install-tools: ok"
