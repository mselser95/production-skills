# Practices: the Elixir service template (service-elixir)

Notes behind the choices in `template/`, checked on 2026-12-08 against Docker Hub tags and Hex metadata. Each choice
states what would reverse it.

## Elixir 1.20.0 on OTP 29

- 1.20.0 is the newest stable Elixir tag published with an OTP 29 image; the pin is by manifest-list digest in
  `image.lock`, and `mix.exs` requires `== 1.20.0`, which the check compares with the image tag.
  Reversal: move to the next 1.20 patch when the image publishes it; re-resolve the digest and the lock together.
- The toolchain image is the FULL one: the slim variant ships no CA certificates, so `mix local.hex` cannot reach
  hex.pm. The runtime image is the slim variant of the same release (no package installed at image build time).

## Hex, rebar3 and the lock

- `mix.lock` carries an outer checksum per package; Hex verifies every download against it. `deps.get --check-locked`
  fails when mix.exs and the lock disagree. Dependencies are exact (`== X.Y.Z`): a range would let the lock drift
  without the check noticing.
- Hex and rebar3 themselves are installed by `make deps` from the network and compared with `HEX_VERSION` and
  `REBAR3_SHA256` in `image.lock`: a mismatch fails closed. This is a drift guard, not a signature check.
- Hex prints advisories and retirements while resolving. On 2026-12-08 it flagged plug 1.20.0 (retired, three advisories)
  and hex_core 0.21.1 (two), so the template pins plug 1.20.4 and forces hex_core 0.22.0 for the dev-only `sbom`
  tool; both bad versions are on `security/known-bad-versions.tsv`.

## Dependencies kept minimal

- `plug` + `bandit`: the HTTP server needs a conn API and a pure-Elixir server; Phoenix is a framework this service does
  not need. `telemetry`: the standard instrumentation API, no exporter chosen for you.
- No JSON library: the only JSON written is the log line, escaped by hand and tested. No Logger backend, no OpenTelemetry.
- `stream_data` for the property tests; `sbom` (Apache-2.0, no licence terms to accept) for the CycloneDX file.

## Architecture rules read compiled code

Source text misses a call with no import (`IO.puts` after an `alias`, a macro expansion). A BEAM file's imports chunk
names every remote call target, so the architecture test reads it, as the Kotlin and Java templates do with bytecode.
What it cannot see is a call whose module is a variable; the core has none by rule, the orchestration has its two ports.

## Offline

The network is cut by the container (`--network none`), plus `HEX_OFFLINE=1`; `mix deps.get --check-locked` is the lock
check and works from the cache. A cold cache fails fast and says to run `make deps`.
