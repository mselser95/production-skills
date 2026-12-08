# unit.mk -- this unit's lane and tool targets. The entry points production.yaml names (`check-fast`, `verify`) are in
# the Makefile that includes this file. Each target prints ONE final line `<target>: ok`, which a failing target never
# prints. No recipe line starts with `-` or ends in `|| true`. Sanitizer, fuzz and release builds use their own build
# directory (build/<preset>), so one gate never reuses another gate's objects.
.PHONY: toolchain fmt fmt-check compile test gcc-test tidy tidy-tests architecture asan tsan hardening fuzz sbom image
.NOTPARALLEL:

CLANG := $(UNIT_DIR)gates/in-toolchain.sh clang
GCC := $(UNIT_DIR)gates/in-toolchain.sh gcc
SANOPTS := ASAN_OPTIONS=halt_on_error=1:detect_leaks=1:abort_on_error=0,UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1
FUZZ_SECONDS ?= 10

toolchain:
	$(CLANG) bash gates/toolchain-check.sh clang
	$(GCC) bash gates/toolchain-check.sh gcc
	@echo "toolchain: ok"

fmt:
	$(UNIT_DIR)gates/in-toolchain.sh --fix clang sh -c 'find src tests fuzz -name "*.cpp" -o -name "*.hpp" | sort | xargs clang-format -i'
	@echo "fmt: ok"

fmt-check:
	$(CLANG) sh -c 'find src tests fuzz -name "*.cpp" -o -name "*.hpp" | sort | xargs clang-format --dry-run -Werror'
	@echo "fmt-check: ok"

# the strict build: every warning of cmake/warnings*.txt is an error (-Werror is the last line of warnings.txt)
compile:
	$(CLANG) sh -c 'cmake --preset dev > /dev/null && cmake --build build/dev --clean-first -j2'
	@echo "compile: ok"

# every unit, property and socket test. A suite that ran nothing, or skipped a test, is refused (gates/run-tests.sh).
test:
	$(CLANG) bash gates/run-tests.sh build/dev/service_tests
	@echo "test: ok"

# the second compiler: g++ with the same sources and warning lists, -Werror, and the same test judgment
gcc-test:
	$(GCC) bash gates/gcc-leg.sh
	@echo "gcc-test: ok"

tidy:
	$(CLANG) sh -c 'cmake --preset dev > /dev/null && grep -E "^(core|orchestration|shell|main) " cmake/sources.txt | cut -d" " -f2 | xargs -P2 -n1 clang-tidy -p build/dev --quiet'
	@echo "tidy: ok"

# the same analysis over the tests and the fuzz targets (their own tests/.clang-tidy lists what it relaxes), from the compile database
# of the dev preset and of the fuzz preset (configured, not built)
tidy-tests:
	$(CLANG) sh -c 'cmake --preset dev > /dev/null && cmake --preset fuzz > /dev/null && grep -E "^test " cmake/sources.txt | cut -d" " -f2 | xargs -P2 -n1 clang-tidy -p build/dev --quiet && grep -E "^fuzz-" cmake/sources.txt | cut -d" " -f2 | xargs -P2 -n1 clang-tidy -p build/fuzz --quiet'
	@echo "tidy-tests: ok"

# the architecture rule: the real core, then its planted-violation fixtures (each must be flagged, the clean control not)
architecture:
	$(CLANG) python3 -I -B gates/arch-check.py
	$(CLANG) python3 -I -B gates/arch-check.py --fixtures
	@echo "architecture: ok"

# the whole suite under AddressSanitizer + UndefinedBehaviorSanitizer (and LeakSanitizer where the container runs it)
asan:
	$(CLANG) sh -c 'cmake --preset asan-ubsan > /dev/null && cmake --build build/asan-ubsan -j2'
	IN_TOOLCHAIN_ENV=$(SANOPTS) $(CLANG) bash gates/run-tests.sh build/asan-ubsan/service_tests
	@echo "asan: ok"

# the whole suite under ThreadSanitizer (the socket tests run 8 client threads against a 4-thread pool)
tsan:
	$(CLANG) sh -c 'cmake --preset tsan > /dev/null && cmake --build build/tsan -j2'
	IN_TOOLCHAIN_ENV=TSAN_OPTIONS=halt_on_error=1:second_deadlock_stack=1 $(CLANG) bash gates/run-tests.sh build/tsan/service_tests
	@echo "tsan: ok"

# the release binary is built with the hardening flags and then READ: readelf on the binary, not the flags file
hardening:
	$(CLANG) sh -c 'cmake --preset release > /dev/null && cmake --build build/release --clean-first -j2 --target service'
	$(CLANG) python3 -I -B gates/hardening-check.py build/release/service build/release
	@echo "hardening: ok"

fuzz:
	$(CLANG) sh -c 'cmake --preset fuzz > /dev/null && cmake --build build/fuzz -j2 --target fuzz_http fuzz_journal'
	IN_TOOLCHAIN_ENV=ASAN_OPTIONS=detect_leaks=1:abort_on_error=0 $(CLANG) bash gates/fuzz-smoke.sh $(FUZZ_SECONDS)
	@echo "fuzz: ok"

# SBOM (CycloneDX JSON) of the toolchain and runtime images and of the third-party ledger (empty), written to build/sbom.json
sbom:
	$(CLANG) sh -c 'mkdir -p build && python3 -I -B gates/sbom.py build/sbom.json'
	@echo "sbom: ok"

# the image build: the Dockerfile builds the release preset and READS the binary it ships (gates/hardening-check.py); no network
image:
	docker build --network none --build-arg CLANG_IMAGE="$$(sed -n 's/^CLANG_IMAGE=//p' $(UNIT_DIR)image.lock)" --build-arg RUNTIME_IMAGE="$$(sed -n 's/^RUNTIME_IMAGE=//p' $(UNIT_DIR)image.lock)" -t <SERVICE>:dev $(UNIT_DIR)
	@echo "image: ok"
