# `check-fast` / `verify` run the host's cargo (a developer's fast loop). The GATES (`make gates`) run the same commands in the pinned
# gate image through gates/in-rust.sh, with no network except `fetch` and `audit`, and add the dependency audit (cargo-deny). Coverage and
# mutation testing are still not here; when they exist they get their own targets rather than being claimed early.
CARGO ?= cargo

.PHONY: check-fast check-nostd verify fmt image fetch rules gate-fmt gate-clippy gate-build gate-test audit gates

# Zone purity, by the COMPILER, as a convenience for a fast local loop: domain
# and app are built for a bare-metal target that has no `std` (so no file,
# socket, clock, thread or environment access compiles there, however it is
# spelled), with `-F unsafe_code` forced on the rustc command line (an
# attribute or a `[lints]` table cannot lower it). Nothing rests on this
# recipe: tests/architecture.rs runs the same compile itself, so editing this
# file cannot turn the property off, and `check-fast` does not call it. The target is installed by
# rust-toolchain.toml (`targets`).
check-nostd:
	$(CARGO) rustc --locked --profile check --manifest-path crates/domain/Cargo.toml --lib --all-features --target thumbv7em-none-eabi -- -F unsafe_code
	$(CARGO) rustc --locked --profile check --manifest-path crates/app/Cargo.toml --lib --all-features --target thumbv7em-none-eabi -- -F unsafe_code

# Cheap gate: format, lints (warnings are errors), the whole test suite, which
# includes the zone-purity compile (tests/architecture.rs, not `check-nostd`).
check-fast:
	$(CARGO) fmt --all --check
	$(CARGO) clippy --workspace --locked --all-targets -- -D warnings
	$(CARGO) test --workspace --locked

# Presubmit. Identical to `check-fast` for now, on purpose: no slower gate
# exists yet, and a target must not promise one.
verify: check-fast

fmt:
	$(CARGO) fmt --all

# ---- the gates, in the pinned gate image (image.lock) ----------------------------------------------------------------------
IN_RUST := gates/in-rust.sh

# The one step of the image's life with network: build it from image/Dockerfile (base digest and cargo-deny hash from image.lock).
image:
	$(IN_RUST) --build-image

# Fill .cache/cargo with the locked dependencies (network); every later gate runs offline from it.
fetch:
	RUST_NETWORK=bridge $(IN_RUST) cargo fetch --locked

# The static rules that tie the unit's promises to its files (hermetic: bash and python3).
rules:
	bash gates/unit-check.sh

gate-fmt:
	$(IN_RUST) cargo fmt --all --check

gate-clippy:
	$(IN_RUST) cargo clippy --workspace --locked --all-targets -- -D warnings

gate-build:
	$(IN_RUST) cargo build --workspace --locked

# Runs the whole suite and judges the summary lines (count floor, none failed, none ignored).
gate-test:
	gates/run-tests.sh

# cargo-deny over the locked tree; needs the network and fails closed without it.
audit:
	gates/audit.sh

gates: rules gate-fmt gate-clippy gate-build gate-test audit
	@echo "gates: ok"
