# Gates of the Flutter unit. Every one runs inside the toolchain container (gates/in-flutter.sh), on a copy of the sources, offline,
# under a 110 s limit (a gate that needs more is a finding: split or speed it up). One heavy job at a time.
#   make image         build the toolchain image from image.lock (network; once per machine / CI run)
#   make deps          pub get --enforce-lockfile (the ONE step with network besides `audit`); fills the pub cache the other gates read
#   make check-fast    format, analyze, test (+ the tools' own red controls)
#   make guard         the guard test alone (each rule on a bad and a good fixture, then the real source)
#   make build         the release build that is possible without privileges (web) + its size budget + the secret scan of the bundle
#   make audit         osv-scanner over pubspec.lock (needs network) and its red control
#   make lock          regenerate pubspec.lock (maintainers; network) and copy it back next to pubspec.yaml
#   make release-apk   NOT run by any gate: the release Android build, with obfuscation (needs the Android SDK, a JDK and accepted licences)
FLUTTER := gates/in-flutter.sh
GATE_TIMEOUT ?= timeout 110
STEP := $(GATE_TIMEOUT) $(FLUTTER) bash gates/steps.sh

.PHONY: image deps format analyze test guard build selftest-tools audit check-fast verify lock release-apk
image:
	$(FLUTTER) --build-image
deps:
	IN_FLUTTER_NETWORK=bridge timeout 590 $(FLUTTER) bash gates/steps.sh deps
format:
	$(STEP) format
analyze:
	$(STEP) analyze
test:
	$(STEP) test
guard:
	$(STEP) guard
selftest-tools:
	$(STEP) selftest-tools
build:
	$(STEP) build
audit:
	$(GATE_TIMEOUT) gates/audit.sh --control
	$(GATE_TIMEOUT) gates/audit.sh
check-fast: format analyze test selftest-tools
verify: check-fast build audit
lock:
	IN_FLUTTER_NETWORK=bridge timeout 590 $(FLUTTER) bash gates/steps.sh lock
	cp .cache/work/app/pubspec.lock pubspec.lock
# Never run by a gate (see README, "What was built"): the Android SDK, a JDK and the Android licences are not in the toolchain image.
# --obfuscate with --split-debug-info keeps symbol names out of the binary; the debug info stays OUT of the repository (build/symbols).
release-apk:
	flutter build apk --release --obfuscate --split-debug-info=build/symbols --dart-define=API_BASE_URL=$(API_BASE_URL)
