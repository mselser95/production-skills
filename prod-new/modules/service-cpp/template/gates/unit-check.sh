#!/usr/bin/env bash
# service-cpp-check.sh [--manifest] [--only RULE] [unit-dir]: hermetic static check of the C++ service template
# (bash + python3, no compiler, no docker, no network, seconds). Default dir: the module's template/.
# Prints `FAIL <rule>: <why>` per violation and `service-cpp-check: ok|FAIL n`. Every rule PARSES its input (the flag
# lists, the presets as JSON, sources.txt, image.lock keys, Makefile rules, C++ sources with comments and literals
# blanked by a lexer, the manifests); an allowlist that does not match fails closed. A rule that crashes reports
# `FAIL <rule>: internal error` (never a traceback, never a silent pass), and `self-count` fails when a rule did not
# reach its end. The check executes NOTHING of the unit it judges: it reads files.
#
# WHAT THIS CHECK CANNOT CATCH (state, do not assume):
#   - the compiled-code architecture rule is the real judge of the zones: gates/arch-check.py reads the compiler's header
#     lists and the core's object files; this check only reads the source text (zones, a text allowlist) and checks that
#     the gate, its fixtures and the Makefile wiring exist and are intact
#   - a PR that edits this script and the files it pins together: that is CODEOWNERS + branch protection on gates/, the
#     workflow and image.lock (a repository setting). In an ASSEMBLED unit gates/unit-check.sh has no module copy to
#     compare with: byte identity with scripts/service-cpp-check.sh is enforced only in the module tree
#   - that an image digest still resolves, or that a flag list is what the compilers accept (the build gates judge that)
#   - a library hidden behind an allowlisted POSIX header, or a vendored source file placed in src/ and listed in
#     sources.txt: both are reviewed code, which is what CODEOWNERS is for
#   - the hardening verdict on a binary: gates/hardening-check.py reads the ELF in the image; this check only proves the
#     gate and its wiring exist
#   - `build-outputs` uses git ls-files and is skipped outside a git work tree
#
# RULES
#   files            every required file exists
#   readable         a symlink, a special file or a file that is not UTF-8 FAILS (never skipped)
#   ascii            every text file of the unit is printable ASCII
#   secrets          no private key material in the tree
#   gitignore        build/ and .cache/ are ignored, and no pattern hides a file of the unit (a bare `core` would hide src/core/)
#   build-outputs    no tracked build/, .cache/, compile_commands.json or object file (git ls-files; skipped outside git)
#   closed-world     every file is known (pinned name or directory pattern) or refused by name
#   sources-listed   cmake/sources.txt parses; every listed file exists with the role of its directory; every .cpp is listed
#   zero-deps        the third-party ledger is header-only; no FetchContent, ExternalProject, add_subdirectory, find_package (but
#                    Threads), package manager, download or system library in CMake; no submodule; every #include is this unit's
#                    own, the standard library or the POSIX allowlist
#   image-digest     image.lock: CLANG_IMAGE, GCC_IMAGE, RUNTIME_IMAGE are name@sha256:<64 hex>, never latest; no other key; versions
#                    are X.Y.Z; no gate names an image directly
#   toolchain        the recorded versions agree with the image tags and CMake's minimum; gates/toolchain-check.sh compares them with
#                    what the image ships; check-fast runs it
#   standard         C++23, required, no extensions, compile_commands.json exported; the GCC leg and the architecture gate use c++23
#   presets          CMakePresets.json: dev, release, asan-ubsan, tsan, fuzz, each with its build preset, Unix Makefiles, the variables
#                    that turn the hardening, the sanitizers and the fuzz targets on, and no weakening cache variable
#   warnings         the strict warning list is complete, -Werror is last, GCC and Clang lists exist, every target takes them, nothing
#                    in the unit turns a warning off
#   hardening        the compile (fortify, assertions, stack protector, stack clash, PIE, trivial auto-var init zero), link and per-architecture
#                    (aarch64: BTI+PAC and -mno-outline-atomics; x86_64: IBT+SHSTK) hardening lists are complete and applied; the hardening gate reads the
#                    ELF (PIE, full RELRO, non-executable stack, stack protector, fortify, branch protection) and the build wiring runs it
#                    on a clean release build
#   sanitizers       asan-ubsan and tsan run the WHOLE suite halting on the first report with leak detection on; the fuzz target runs
#                    the fuzz smoke; nothing weakens a sanitizer or adds a container privilege
#   dockerfile       multi-stage from the lock's images, release preset, tests off, the build stage READS the binary it ships
#                    (gates/hardening-check.py), non-root numeric USER, no network fetch, SIGTERM
#   targets          check-fast and verify exist and run their steps in order; no mutation or audit target is claimed; every target
#                    prints its final ok line; no recipe line cannot fail
#   isolation        gates/in-toolchain.sh: no network, read-only root, the unit mounted READ-ONLY with build/ the one writable directory
#                    (the explicit IN_TOOLCHAIN_FIX mode adds src, tests and fuzz and only `fmt` may use it), no capability, no new
#                    privileges, non-root, bounded, no orphan-prone pattern (timeout docker, removal by name, cidfile, detached run); every
#                    recipe line that compiles or analyses runs through it; the image build runs with --network none
#   tests-judged     the runner's summary line is the verdict (N >= 1, 0 failed, 0 skipped) in every run: plain, sanitizer, GCC
#   suppressions     no pragma that silences a diagnostic, no sanitizer opt-out, no bare or region NOLINT, none in the pure zones; production
#                    sources never assign a test seam (accept_fn, probe_consume_fn, on_probe_begin, on_admission_gap)
#   zones            core / orchestration / shell exist, each opens its namespace, and the core and the orchestration include only
#                    their allowed headers and none of the impure constructs (text rules; the compiled gate is the real one)
#   arch-test        gates/arch-check.py has its include, source and symbol families, a pure allowlist, the forbidden-symbol
#                    pattern and 26 planted-violation fixtures (the clean control among them) that declare what they must trigger
#   env-one-place    getenv and friends appear only in src/shell/config.cpp, once; every SVC_* variable is read there
#   endpoints        the six routes; readiness tests draining, a failed recovery, then the POSITIVE recovered state; the order in
#                    main (config, block signals, listener, recovery, wait, drain flag, stop); the server's deadlines and bounds
#   recovery-rules   recovery runs once, applies every entry, rebuilds the window at last occurrence, fails naming index and id,
#                    swaps state in only after the whole journal; the journal decoder's faults; the required tests exist
#   exhaustive-kind  no default branch over the closed enumerations but the one that returns UnknownKind; no fallback to withdrawal
#   http-limits      the parser's caps and statuses, from_chars, no unchecked C string or number function anywhere, fuzz targets
#                    and their seed corpora
#   observability    spans.yaml and emitted-metrics.yaml parse, names follow the grammar, emitted_by files create the span, every
#                    declared metric is exposed by the source
#   production-yaml  every `file::TEST name` names a real test; gates are the Makefile targets; language is cpp
#   test-sources     tests may not exit, skip, disable code, shell out or seed from the clock; unique names; at least 60; the seed
#                    is fixed and printed on a failure
#   workflow-paths   the workflow `paths` filters cover every build file and agree between triggers; no schedule; actions pinned
#                    by commit; read-only token; no secrets; ONE job with a timeout of at most 25 minutes and a cache of build/
#                    keyed on the content of the build files, sources and image.lock
#   gate-copy        (module tree only) gates/unit-check.sh is byte-identical to scripts/service-cpp-check.sh; gates are executable
#   service-name     production.yaml `name` is the slot or lower kebab-case; the CMake project is `service`
#   manifest         (--manifest only) module.json: id == directory, language cpp, every template file matches a placement glob
#   self-count       every rule reached its end
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
manifest=0; only=""; dir=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --manifest) manifest=1; shift ;;
    --only) [ "$#" -ge 2 ] || { echo "usage: service-cpp-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2; }; only="$2"; shift 2 ;;
    -*) echo "usage: service-cpp-check.sh [--manifest] [--only RULE] [unit-dir]" >&2; exit 2 ;;
    *) dir="$1"; shift ;;
  esac
done
if [ -n "$dir" ]; then d="$dir"; elif [ -d "$here/template" ]; then d="$here/template"; else d="$here"; fi
exec python3 -I -B - "$d" "$manifest" "$only" "$here" "${BASH_SOURCE[0]}" <<'PYEOF'
import fnmatch, json, os, re, subprocess, sys

d, manifest, only, here, selfpath = sys.argv[1], sys.argv[2] == "1", sys.argv[3], sys.argv[4], os.path.abspath(sys.argv[5])
fails = []
RAN_END = set()
RULES = ["files", "readable", "ascii", "secrets", "gitignore", "build-outputs", "closed-world", "sources-listed", "zero-deps", "image-digest",
         "toolchain", "standard", "presets", "warnings", "hardening", "sanitizers", "dockerfile", "targets", "isolation", "tests-judged",
         "suppressions", "zones", "arch-test", "env-one-place", "endpoints", "recovery-rules", "exhaustive-kind", "http-limits",
         "observability", "production-yaml", "test-sources", "workflow-paths", "gate-copy", "service-name", "manifest", "self-count"]
if only and only not in RULES:
    print("unknown rule: " + only, file=sys.stderr)
    sys.exit(2)


def fail(rule, why):
    if not only or only == rule:
        fails.append("FAIL %s: %s" % (rule, why))


def isreg(p):
    return os.path.isfile(p) and not os.path.islink(p)  # a fifo or a link is never opened (it would block or escape)


def rd(rel):
    p = os.path.join(d, rel)
    if not isreg(p):
        return None
    try:
        with open(p, encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return None


def walk():
    """Every path under the unit, relative, skipping only the build directory (named by gitignore and build-outputs)."""
    out = []
    for root, dirs, files in os.walk(d):
        # the skipped names are skipped only when they are real directories: a SYMLINK named build, .cache or .git is reported
        # (readable fails it), never silently passed over
        dirs[:] = sorted(x for x in dirs if x not in (".git", "build", ".cache") or os.path.islink(os.path.join(root, x)))
        for n in sorted(files + [x for x in dirs if os.path.islink(os.path.join(root, x))]):
            out.append(os.path.relpath(os.path.join(root, n), d))
        for x in dirs:
            if not os.listdir(os.path.join(root, x)):
                out.append(os.path.relpath(os.path.join(root, x), d) + "/")
    return sorted(set(out))


ALL = walk()


# ---- a C++ lexer: blank comments and string/char literal CONTENT (raw strings included), keep code ---------------------
def strip_cpp(s, keep=False):
    """Source with comments (and, unless `keep`, string and character literal contents) replaced by spaces (newlines kept)."""
    out, i, n = [], 0, len(s)

    def blank(a, b):
        out.append(s[a:b] if keep else re.sub(r"[^\n]", " ", s[a:b]))

    while i < n:
        two = s[i:i + 2]
        c = s[i]
        if two == "//":
            j = s.find("\n", i); j = n if j < 0 else j
            out.append(" " * (j - i)); i = j
        elif two == "/*":
            j = s.find("*/", i + 2); j = n if j < 0 else j + 2
            out.append(re.sub(r"[^\n]", " ", s[i:j])); i = j
        elif c == "R" and s.startswith('R"', i) and (i == 0 or not (s[i - 1].isalnum() or s[i - 1] == "_")):
            m = re.match(r'R"([^(\s]{0,16})\(', s[i:])
            if m:
                end = s.find(")" + m.group(1) + '"', i)
                end = n if end < 0 else end + len(m.group(1)) + 2
                out.append('R"'); blank(i + 2, end - 1); out.append('"'); i = end
            else:
                out.append(c); i += 1
        elif c == '"' or (c == "'" and not (i > 0 and (s[i - 1].isalnum() or s[i - 1] == "_"))):
            j = i + 1
            while j < n and s[j] != c and s[j] != "\n":
                j += 2 if s[j] == "\\" else 1
            out.append(c); blank(i + 1, j); out.append(c); i = j + 1
        else:
            out.append(c); i += 1
    return "".join(out)


def src_files(*subs):
    return [p for p in ALL if p.startswith(tuple(x + "/" for x in subs)) and p.endswith((".cpp", ".hpp")) and "/archfixtures/" not in p]


# ---- parsers ---------------------------------------------------------------------------------------------------------
def kv_lock(text):
    """image.lock: KEY=VALUE lines, comments and blanks skipped; returns (dict, duplicate keys, malformed lines)."""
    out, dup, bad = {}, [], []
    for line in (text or "").splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        m = re.fullmatch(r"([A-Z][A-Z0-9_]*)=(.*)", line)
        if not m:
            bad.append(line[:60]); continue
        if m.group(1) in out:
            dup.append(m.group(1))
        out[m.group(1)] = m.group(2)
    return out, dup, bad


def flag_list(text):
    """cmake/*.txt: one flag per line, `#` lines and blanks skipped; (flags, bad lines)."""
    flags, bad = [], []
    for line in (text or "").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        (flags if re.fullmatch(r"-[A-Za-z0-9_=+,.:-]+", line) else bad).append(line)
    return flags, bad


def make_rules(*texts):
    """{target: (prereqs, [recipe lines])} over the given Makefile texts (rules, tab-indented recipes, variables skipped)."""
    rules, cur = {}, None
    for text in texts:
        for line in (text or "").splitlines():
            m = re.match(r"^([A-Za-z0-9_.-]+(?: [A-Za-z0-9_.-]+)*)\s*:(?![=:])\s*(.*)$", line)
            if line.startswith("\t") and cur:
                for t in cur:
                    rules[t][1].append(line[1:])
            elif m and not line.startswith(("#", "\t")):
                cur = m.group(1).split()
                for t in cur:
                    if t.startswith(".") and t != ".DEFAULT_GOAL":
                        continue
                    pre = [x for x in m.group(2).split() if not x.startswith("#")] if "#" not in m.group(2) else m.group(2).split("#")[0].split()
                    rules.setdefault(t, ([], []))[0].extend(pre)
            elif not line.strip() or line.startswith("#"):
                continue
            elif not line.startswith("\t"):
                cur = None
    return rules


def parse_yaml_list(text):
    """The manifests' subset: `- name: x` then `  key: value` lines; comments and blanks skipped. (items, bad lines)."""
    items, bad = [], []
    for line in text.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        m = re.fullmatch(r"- name: (.+)", line)
        if m:
            items.append({"name": m.group(1).strip()}); continue
        m = re.fullmatch(r"  ([a-z_]+): (.*)", line)
        if m and items:
            items[-1][m.group(1)] = m.group(2).strip(); continue
        bad.append(line[:60])
    return items, bad


def sources_txt(text):
    """cmake/sources.txt: `<role> <path>` lines; ([(role, path)], bad lines)."""
    rows, bad = [], []
    for line in (text or "").splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        m = re.fullmatch(r"(core|orchestration|shell|main|test|fuzz-http|fuzz-journal) ([A-Za-z0-9_./-]+\.cpp)", line)
        (rows if m else bad).append((m.group(1), m.group(2)) if m else line[:60])
    return rows, bad


def rule(name):
    """Run a rule body under a guard: a crash is one FAIL naming the rule, never a traceback."""
    def deco(fn):
        try:
            fn()
            RAN_END.add(name)
        except Exception as e:  # noqa: BLE001 - the rule's own crash is a finding
            fail(name, "internal error: %s: %s" % (type(e).__name__, str(e)[:120]))
        return fn
    return deco


IMG, IMGDUP, IMGBAD = kv_lock(rd("image.lock"))
MAKE = rd("Makefile") or ""
UMK = rd("unit.mk") or ""
RULESET = make_rules(MAKE, UMK)
WF = rd(".github/workflows/cpp-unit.yml") or ""
PROD = rd("production.yaml") or ""
CMAKE = rd("CMakeLists.txt") or ""
CMAKEC = "\n".join(x.split("#")[0] for x in CMAKE.splitlines())  # CMake comments blanked (a `#` inside a quoted string is not used here)
INTOOL = rd("gates/in-toolchain.sh") or ""
SRCTXT = rd("cmake/sources.txt") or ""

FIXTURES = {"include_chrono": "include:chrono", "include_random": "include:random", "include_thread": "include:thread",
            "include_fstream": "include:fstream", "include_iostream": "include:iostream", "include_cstdio": "include:cstdio",
            "include_cstdlib": "include:cstdlib", "include_unistd": "include:unistd.h", "include_mutex": "include:mutex",
            "include_atomic": "include:atomic", "include_orchestration": "include:orchestration/seen_window.hpp",
            "include_shell": "include:shell/metrics.hpp", "calls_getenv": "symbol:getenv", "calls_time": "symbol:time",
            "calls_clock": "symbol:clock_gettime", "calls_rand": "symbol:rand", "calls_pthread": "symbol:pthread_self",
            "calls_io": "symbol:puts", "calls_exit": "symbol:exit", "throws": "symbol:__cxa_throw", "global_mutable": "data:counter",
            "static_local": "data:", "raw_new": "source:new", "raw_malloc": "source:malloc", "try_catch": "source:try", "clean": "none"}
GATES = ["gates/in-toolchain.sh", "gates/toolchain-check.sh", "gates/run-tests.sh", "gates/gcc-leg.sh", "gates/arch-check.py",
         "gates/hardening-check.py", "gates/fuzz-smoke.sh", "gates/sbom.py", "gates/unit-check.sh"]
REQUIRED = (["CMakeLists.txt", "CMakePresets.json", "cmake/sources.txt", "cmake/warnings.txt", "cmake/warnings-gcc.txt", "cmake/warnings-clang.txt",
             "cmake/hardening.txt", "cmake/hardening-link.txt", "cmake/hardening-x86_64.txt", "cmake/hardening-aarch64.txt", ".clang-format",
             ".clang-tidy", ".gitattributes", "Makefile", "unit.mk", "Dockerfile", "image.lock", "production.yaml", "README.md", ".gitignore", ".dockerignore",
             ".editorconfig", ".github/workflows/cpp-unit.yml", "observability/spans.yaml", "observability/emitted-metrics.yaml",
             "security/third-party.tsv", "tests/harness.hpp", "tests/main.cpp", "tests/test_support.hpp", "tests/.clang-tidy", "fuzz/.clang-tidy"]
            + GATES + ["tests/archfixtures/%s/bad.cpp" % f for f in FIXTURES]
            + ["fuzz/fuzz_http_parser.cpp", "fuzz/fuzz_journal.cpp"])


@rule("files")
def _():
    for f in REQUIRED:
        if not isreg(os.path.join(d, f)):
            fail("files", "missing %s" % f)
    if not IMG:
        fail("files", "image.lock holds no KEY=VALUE pin")
    for dup in IMGDUP:
        fail("files", "image.lock repeats %s" % dup)
    for b in IMGBAD:
        fail("files", "image.lock holds a line that is neither a comment nor KEY=VALUE: %s" % b)


@rule("readable")
def _():
    for p in ALL:
        full = os.path.join(d, p.rstrip("/"))
        if os.path.islink(full):
            fail("readable", "%s is a symlink" % p)
        elif p.endswith("/"):
            continue
        elif not os.path.isfile(full):
            fail("readable", "%s is not a regular file" % p)
        else:
            try:
                open(full, encoding="utf-8").read()
            except (OSError, UnicodeDecodeError):
                fail("readable", "%s is not readable UTF-8 text" % p)


@rule("ascii")
def _():
    for p in ALL:
        t = rd(p)
        if t is None:
            continue
        for k, line in enumerate(t.splitlines(), 1):
            if re.search(r"[^\x09\x20-\x7e]", line):
                fail("ascii", "%s:%d holds a non-ASCII or control character" % (p, k)); break


@rule("secrets")
def _():
    needle = "-----BEGIN " + "(?:[A-Z]+ )?PRIVATE KEY"
    for p in ALL:
        t = rd(p)
        if t and re.search(needle, t):
            fail("secrets", "%s holds private key material" % p)


@rule("gitignore")
def _():
    lines = (rd(".gitignore") or "").splitlines()
    for pat in ("build/", ".cache/"):
        if pat not in lines:
            fail("gitignore", ".gitignore does not ignore %s" % pat)
    # an ignore pattern that would hide a source file of the unit (a bare `core` would hide src/core/)
    src = [p for p in ALL if not p.endswith("/") and not p.startswith((".git/", "build/"))]
    for ln in lines:
        ln = ln.strip()
        if not ln or ln.startswith(("#", "!")):
            continue
        pat = ln.rstrip("/")
        for p in src:
            parts = p.split("/")
            hit = fnmatch.fnmatchcase(p, pat.lstrip("/")) if "/" in pat.strip("/") or ln.startswith("/") else any(fnmatch.fnmatchcase(c, pat) for c in parts)
            if hit and not p.startswith(".gitignore"):
                fail("gitignore", ".gitignore pattern %s ignores %s, a file of the unit" % (ln, p)); break


@rule("build-outputs")
def _():
    if not os.path.exists(os.path.join(d, ".git")) and subprocess.run(["git", "-C", d, "rev-parse", "--is-inside-work-tree"], capture_output=True).returncode != 0:
        return
    r = subprocess.run(["git", "-C", d, "ls-files", "-z"], capture_output=True)
    if r.returncode != 0:
        return
    for f in r.stdout.decode("utf-8", "replace").split("\0"):
        if re.match(r"(?:build|\.cache)/|compile_commands\.json$|.*\.(?:o|a)$", f):
            fail("build-outputs", "%s is tracked: a build output or cache must not be committed" % f)


ZONES = ("core", "orchestration", "shell")
KNOWN_FILES = set(REQUIRED) | {"tests/archfixtures/", "fuzz/corpus/"}


@rule("closed-world")
def _():
    for p in ALL:
        if p.endswith("/"):
            continue
        if p in KNOWN_FILES:
            continue
        if re.fullmatch(r"src/(?:core|orchestration|shell)/[a-z_]+\.(?:cpp|hpp)", p):
            continue
        if re.fullmatch(r"tests/[a-z_]+\.(?:cpp|hpp)", p) or re.fullmatch(r"fuzz/corpus/(?:http|journal)/[a-z0-9-]+", p):
            continue
        fail("closed-world", "%s is not a known file of this unit (refused by name)" % p)


@rule("sources-listed")
def _():
    rows, bad = sources_txt(SRCTXT)
    for b in bad:
        fail("sources-listed", "cmake/sources.txt: a line outside the grammar `<role> <path>`: %s" % b)
    listed = {}
    for role, path in rows:
        if path in listed:
            fail("sources-listed", "%s is listed twice" % path)
        listed[path] = role
        if not isreg(os.path.join(d, path)):
            fail("sources-listed", "%s is listed but does not exist" % path)
        want = {"core": "src/core/", "orchestration": "src/orchestration/", "shell": "src/shell/", "main": "src/shell/main.cpp",
                "test": "tests/", "fuzz-http": "fuzz/fuzz_http_parser.cpp", "fuzz-journal": "fuzz/fuzz_journal.cpp"}[role]
        if not path.startswith(want):
            fail("sources-listed", "%s has role %s but does not live in %s" % (path, role, want))
        if role == "shell" and path == "src/shell/main.cpp":
            fail("sources-listed", "src/shell/main.cpp has role shell: the library would define main twice")
    for p in ALL:
        if p.endswith(".cpp") and "/archfixtures/" not in p and p not in listed:
            fail("sources-listed", "%s is not listed in cmake/sources.txt: it is not built, tested or analysed" % p)
    if not any(r == "core" for r, _p in rows) or not any(r == "test" for r, _p in rows):
        fail("sources-listed", "cmake/sources.txt lists no core unit or no test")


STD_HEADERS = {"algorithm", "array", "atomic", "cerrno", "charconv", "chrono", "compare", "concepts", "condition_variable", "csignal", "cstddef",
               "cstdint", "cstdio", "cstdlib", "cstring", "ctime", "deque", "expected", "fstream", "functional", "iterator", "limits", "map",
               "memory", "mutex", "optional", "random", "set", "span", "sstream", "string", "string_view", "thread", "type_traits", "unordered_set",
               "utility", "variant", "vector"}
POSIX_HEADERS = {"arpa/inet.h", "netinet/in.h", "poll.h", "pthread.h", "sys/eventfd.h", "sys/socket.h", "unistd.h"}


@rule("zero-deps")
def _():
    t = rd("security/third-party.tsv") or ""
    rows = [x for x in t.splitlines() if x.strip() and not x.startswith("#")]
    if not rows or rows[0].split("\t") != ["name", "version", "url", "sha256"]:
        fail("zero-deps", "security/third-party.tsv lacks its header row (name, version, url, sha256)")
    if len(rows) > 1:
        fail("zero-deps", "security/third-party.tsv lists %d third-party source(s): a dependency needs a hash-pinned fetch, a deny list, an offline proof and an audit step first (rule zero-deps)" % (len(rows) - 1))
    for pat, what in ((r"\bFetchContent\w*\b", "FetchContent"), (r"\bExternalProject\w*\b", "ExternalProject"), (r"\badd_subdirectory\b", "add_subdirectory"),
                      (r"\bCPM\w*\b", "CPM"), (r"\bconan\w*\b|\bvcpkg\w*\b", "a package manager"), (r"\bfind_package\s*\(\s*(?!Threads\b)\w+", "find_package of something other than Threads"),
                      (r"\bfind_library\b|\bpkg_check_modules\b|\bpkg_search_module\b", "find_library or pkg-config"), (r"\bfile\s*\(\s*DOWNLOAD\b", "file(DOWNLOAD)"),
                      (r"\btarget_link_libraries\([^)]*\b(?:ssl|crypto|curl|boost\w*|z|png)\b", "a system library")):
        if re.search(pat, CMAKEC, re.I):
            fail("zero-deps", "CMakeLists.txt uses %s" % what)
    if isreg(os.path.join(d, ".gitmodules")) or os.path.exists(os.path.join(d, ".gitmodules")):
        fail("zero-deps", ".gitmodules exists")
    inc = re.compile(r'^\s*#\s*include\s*([<"])([^>"]+)[>"]', re.M)
    for p in src_files("src", "tests", "fuzz"):
        code = strip_cpp(rd(p) or "", True)
        for m in inc.finditer(code):
            kind, name = m.group(1), m.group(2)
            if kind == "<":
                if name not in STD_HEADERS and name not in POSIX_HEADERS:
                    fail("zero-deps", "%s includes <%s>, outside the standard library and POSIX allowlist" % (p, name))
            else:
                base = os.path.dirname(p)
                if not (isreg(os.path.join(d, "src", name)) or isreg(os.path.join(d, base, name))):
                    fail("zero-deps", "%s includes \"%s\" which is not a file of this unit" % (p, name))


@rule("image-digest")
def _():
    for key in ("CLANG_IMAGE", "GCC_IMAGE", "RUNTIME_IMAGE"):
        v = IMG.get(key)
        if v is None:
            fail("image-digest", "image.lock has no %s" % key); continue
        if not re.fullmatch(r"[a-z0-9][a-z0-9./_-]*(?::[A-Za-z0-9._-]+)?@sha256:[0-9a-f]{64}", v) or re.search(r":latest@", v):
            fail("image-digest", "%s is not name[:tag]@sha256:<64 hex>, or is :latest: %s" % (key, v[:60]))
    for key in IMG:
        if key not in ("CLANG_IMAGE", "GCC_IMAGE", "RUNTIME_IMAGE", "CLANG_VERSION", "CMAKE_VERSION", "GCC_VERSION"):
            fail("image-digest", "image.lock has an unknown key %s" % key)
    for key in ("CLANG_VERSION", "CMAKE_VERSION", "GCC_VERSION"):
        if not re.fullmatch(r"\d+\.\d+\.\d+", IMG.get(key, "")):
            fail("image-digest", "image.lock %s is not X.Y.Z" % key)
    for name in ("Dockerfile", "Makefile", "unit.mk", "gates/in-toolchain.sh", "gates/gcc-leg.sh"):
        for ln in (rd(name) or "").splitlines():
            if ln.lstrip().startswith("#"):
                continue
            if re.match(r"FROM\s+(?!\$\{[A-Z_]+\})\S+", ln) or re.search(r"docker (?:run|pull)\b[^\n]*\b(?:silkeh|gcc:|ubuntu|debian|gcr\.io)\S*", ln):
                fail("image-digest", "%s names an image directly instead of reading image.lock: %s" % (name, ln.strip()[:70]))


@rule("toolchain")
def _():
    cl, gc = IMG.get("CLANG_IMAGE", ""), IMG.get("GCC_IMAGE", "")
    m = re.search(r":(\d+)(?:[.-][\w.]*)?@", cl)
    if not m or not IMG.get("CLANG_VERSION", "").startswith(m.group(1) + "."):
        fail("toolchain", "CLANG_VERSION %s is not of the major in the CLANG_IMAGE tag" % IMG.get("CLANG_VERSION"))
    m = re.search(r":(\d+)(?:[.-][\w.]*)?@", gc)
    if not m or not IMG.get("GCC_VERSION", "").startswith(m.group(1) + "."):
        fail("toolchain", "GCC_VERSION %s is not of the major in the GCC_IMAGE tag" % IMG.get("GCC_VERSION"))
    mc = re.search(r"cmake_minimum_required\(VERSION (\d+)\.(\d+)\)", CMAKEC)
    cv = IMG.get("CMAKE_VERSION", "0.0.0").split(".")
    if not mc or (int(mc.group(1)), int(mc.group(2))) > (int(cv[0]), int(cv[1])):
        fail("toolchain", "cmake_minimum_required is missing or newer than CMAKE_VERSION")
    tc = rd("gates/toolchain-check.sh") or ""
    for need in ("CLANG_VERSION", "CMAKE_VERSION", "GCC_VERSION"):
        if need not in tc:
            fail("toolchain", "gates/toolchain-check.sh does not compare %s with the compiler it finds" % need)
    if "toolchain" not in RULESET:
        fail("toolchain", "there is no `toolchain` target")
    msteps = re.search(r"-C \$\(UNIT_DIR\) ([a-z -]+)", "\n".join(RULESET.get("check-fast", ([], []))[1]))
    if not msteps or "toolchain" not in msteps.group(1).split():
        fail("toolchain", "check-fast does not run the toolchain target")


@rule("standard")
def _():
    if not re.search(r"set\(CMAKE_CXX_STANDARD 23\)", CMAKEC):
        fail("standard", "CMakeLists.txt does not set CMAKE_CXX_STANDARD 23")
    if not re.search(r"set\(CMAKE_CXX_STANDARD_REQUIRED ON\)", CMAKEC):
        fail("standard", "CMAKE_CXX_STANDARD_REQUIRED is not ON")
    if not re.search(r"set\(CMAKE_CXX_EXTENSIONS OFF\)", CMAKEC):
        fail("standard", "CMAKE_CXX_EXTENSIONS is not OFF (-std=gnu++ would be used)")
    if not re.search(r"set\(CMAKE_EXPORT_COMPILE_COMMANDS ON\)", CMAKEC):
        fail("standard", "compile_commands.json is not exported (clang-tidy and the hardening check read it)")
    for f in ("gates/gcc-leg.sh", "gates/arch-check.py"):
        if "-std=c++23" not in (rd(f) or ""):
            fail("standard", "%s does not compile with -std=c++23" % f)
    for p in src_files("src"):
        if re.search(r"#\s*include\s*<(?:format|print|generator|stdfloat)>", rd(p) or ""):
            fail("standard", "%s includes a header the pinned libstdc++ and Clang pair does not both ship" % p)


@rule("presets")
def _():
    t = rd("CMakePresets.json")
    if t is None:
        fail("presets", "CMakePresets.json is missing"); return
    j = json.loads(t)
    pre = {p["name"]: p for p in j.get("configurePresets", [])}
    for name in ("dev", "release", "asan-ubsan", "tsan", "fuzz"):
        p = pre.get(name)
        if p is None:
            fail("presets", "no configure preset %s" % name); continue
        if p.get("generator") != "Unix Makefiles":
            fail("presets", "preset %s generator is %r (the pinned images ship no Ninja)" % (name, p.get("generator")))
        if p.get("binaryDir") != "${sourceDir}/build/${presetName}":
            fail("presets", "preset %s binaryDir is not under build/${presetName}" % name)
        if name not in {b.get("name") for b in j.get("buildPresets", []) if b.get("configurePreset") == name}:
            fail("presets", "no build preset for %s" % name)
    cv = lambda n: (pre.get(n) or {}).get("cacheVariables", {})  # noqa: E731
    if cv("release").get("SVC_HARDEN") != "ON" or "-DNDEBUG" not in cv("release").get("CMAKE_CXX_FLAGS_RELEASE", ""):
        fail("presets", "release does not set SVC_HARDEN ON with NDEBUG")
    if cv("asan-ubsan").get("SVC_SANITIZE") != "address;undefined":
        fail("presets", "asan-ubsan does not set SVC_SANITIZE to address;undefined")
    if cv("tsan").get("SVC_SANITIZE") != "thread":
        fail("presets", "tsan does not set SVC_SANITIZE to thread")
    if cv("fuzz").get("SVC_FUZZ") != "ON":
        fail("presets", "fuzz does not set SVC_FUZZ ON")
    for name, p in pre.items():
        for k, v in p.get("cacheVariables", {}).items():
            if re.search(r"(?:Wno|-w\b|Wno-error|fno-sanitize)", str(v)) or k in ("CMAKE_CXX_COMPILER", "CMAKE_TOOLCHAIN_FILE"):
                fail("presets", "preset %s sets %s=%s: it moves the compiler or weakens a check" % (name, k, v))


WARN_REQ = ["-Wall", "-Wextra", "-Wpedantic", "-Wconversion", "-Wsign-conversion", "-Wshadow", "-Wnon-virtual-dtor", "-Wold-style-cast", "-Wcast-align",
            "-Wnull-dereference", "-Wformat=2", "-Werror"]


@rule("warnings")
def _():
    common, bad = flag_list(rd("cmake/warnings.txt"))
    for b in bad:
        fail("warnings", "cmake/warnings.txt: a line that is not one flag: %s" % b)
    for w in WARN_REQ:
        if w not in common:
            fail("warnings", "cmake/warnings.txt lacks %s" % w)
    if common and common[-1] != "-Werror":
        fail("warnings", "-Werror is not the last line of cmake/warnings.txt")
    for f, need in (("cmake/warnings-gcc.txt", "-Wuseless-cast"), ("cmake/warnings-clang.txt", "-Wthread-safety")):
        fl, b2 = flag_list(rd(f))
        for b in b2:
            fail("warnings", "%s: a line that is not one flag: %s" % (f, b))
        if need not in fl:
            fail("warnings", "%s lacks %s" % (f, need))
    for needle in ("svc_read_list(warnings.txt WARNINGS)", "svc_read_list(warnings-gcc.txt WARNINGS_EXTRA)", "svc_read_list(warnings-clang.txt WARNINGS_EXTRA)",
                   "set(common_compile ${WARNINGS} ${WARNINGS_EXTRA})"):
        if needle not in CMAKEC:
            fail("warnings", "CMakeLists.txt does not read the warning lists (%s)" % needle)
    for tgt in ("service", "service_tests"):
        if not re.search(r"target_compile_options\(%s PRIVATE \$\{common_compile\}" % tgt, CMAKEC):
            fail("warnings", "target %s is not built with the common compile options" % tgt)
    for name in ["CMakeLists.txt", "CMakePresets.json", "Makefile", "unit.mk", "Dockerfile", "gates/gcc-leg.sh", "gates/arch-check.py"] + [p for p in ALL if p.startswith("cmake/")]:
        t = "\n".join(x for x in (rd(name) or "").splitlines() if not x.lstrip().startswith("#"))
        if re.search(r"(?<![A-Za-z])-Wno-|-Wno\b|\s-w\s|-Wno-error|-fpermissive|-Wno-everything", t):
            fail("warnings", "%s weakens a warning (-Wno-*, -w, -fpermissive)" % name)
    g = rd("gates/gcc-leg.sh") or ""
    if "flags warnings.txt" not in g or "flags warnings-gcc.txt" not in g:
        fail("warnings", "gates/gcc-leg.sh does not read both warning lists")


HARD_REQ = ["-U_FORTIFY_SOURCE", "-D_FORTIFY_SOURCE=3", "-D_GLIBCXX_ASSERTIONS", "-fstack-protector-strong", "-fstack-clash-protection", "-fPIE", "-ftrivial-auto-var-init=zero"]
HARD_LINK_REQ = ["-pie", "-Wl,-z,relro", "-Wl,-z,now", "-Wl,-z,noexecstack"]


@rule("hardening")
def _():
    comp, b1 = flag_list(rd("cmake/hardening.txt"))
    link, b2 = flag_list(rd("cmake/hardening-link.txt"))
    for b in b1 + b2:
        fail("hardening", "a hardening list line that is not one flag: %s" % b)
    for f in HARD_REQ:
        if f not in comp:
            fail("hardening", "cmake/hardening.txt lacks %s" % f)
    # -fno-plt in ANY place a flag can come from: every cmake/*.txt list, CMakeLists.txt, the presets, and the Makefiles (comments aside)
    for rel in [x for x in ALL if x.startswith("cmake/") and x.endswith(".txt")] + ["CMakeLists.txt", "CMakePresets.json", "Makefile", "unit.mk"]:
        live = "\n".join(re.sub(r"#.*$", "", ln) for ln in (rd(rel) or "").splitlines())
        if re.search(r"-fno-plt\b", live):
            fail("hardening", "%s has -fno-plt: it makes calls to the BTI-unmarked static libgcc atomics helpers indirect, and a BTI binary dies with SIGILL on them (and with -z now it buys nothing)" % rel)
    for f in HARD_LINK_REQ:
        if f not in link:
            fail("hardening", "cmake/hardening-link.txt lacks %s" % f)
    x86, _b = flag_list(rd("cmake/hardening-x86_64.txt"))
    arm, _b = flag_list(rd("cmake/hardening-aarch64.txt"))
    if x86 != ["-fcf-protection=full"]:
        fail("hardening", "cmake/hardening-x86_64.txt is not exactly -fcf-protection=full")
    if arm != ["-mbranch-protection=standard"]:
        fail("hardening", "cmake/hardening-aarch64.txt is not exactly -mbranch-protection=standard")
    for needle in ("svc_read_list(hardening.txt HARDEN_COMPILE)", "svc_read_list(hardening-link.txt HARDEN_LINK)",
                   "svc_read_list(hardening-${CMAKE_SYSTEM_PROCESSOR}.txt HARDEN_ARCH)", "list(APPEND common_link ${HARDEN_LINK})"):
        if needle not in CMAKEC:
            fail("hardening", "CMakeLists.txt does not apply the hardening lists (%s)" % needle)
    hc = rd("gates/hardening-check.py") or ""
    code = "\n".join(x for x in hc.splitlines() if not x.lstrip().startswith("#"))
    for chk in ("pie", "relro", "nx-stack", "stack-protector", "fortify", "branch"):
        if 'fail("%s"' % chk not in code:
            fail("hardening", "gates/hardening-check.py has no `%s` check" % chk)
    if '"stack-clash"' not in code:
        fail("hardening", "gates/hardening-check.py has no `stack-clash` check")
    for tok in ("readelf", "__stack_chk_fail", "GNU_RELRO", "BIND_NOW", "GNU_STACK", '"BTI" not in notes', '"PAC" not in notes', '"-D_GLIBCXX_ASSERTIONS"', '"-ftrivial-auto-var-init=zero"', '"IBT" not in notes', '"SHSTK" not in notes', "compile_commands.json", "-fstack-clash-protection"):
        if tok not in code:
            fail("hardening", "gates/hardening-check.py does not read %s" % tok)
    rec = "\n".join(RULESET.get("hardening", ([], []))[1])
    if "--preset release" not in rec or "gates/hardening-check.py build/release/service build/release" not in rec:
        fail("hardening", "the hardening target does not build the release preset and run hardening-check.py on the built binary")
    if "--clean-first" not in rec:
        fail("hardening", "the hardening target does not rebuild from clean (a stale binary could pass)")


@rule("sanitizers")
def _():
    a = "\n".join(RULESET.get("asan", ([], []))[1])
    t = "\n".join(RULESET.get("tsan", ([], []))[1])
    f = "\n".join(RULESET.get("fuzz", ([], []))[1])
    if "--preset asan-ubsan" not in a or "gates/run-tests.sh build/asan-ubsan/service_tests" not in a:
        fail("sanitizers", "the asan target does not build and run the whole suite under the asan-ubsan preset")
    if not re.search(r"\bSANOPTS\b", a) or "halt_on_error=1" not in UMK or "detect_leaks=1" not in UMK:
        fail("sanitizers", "the asan run does not halt on the first report with leak detection on")
    if "--preset tsan" not in t or "gates/run-tests.sh build/tsan/service_tests" not in t or "TSAN_OPTIONS=halt_on_error=1" not in t:
        fail("sanitizers", "the tsan target does not build and run the whole suite under ThreadSanitizer halting on the first report")
    if "--preset fuzz" not in f or "gates/fuzz-smoke.sh" not in f:
        fail("sanitizers", "the fuzz target does not build the fuzz preset and run gates/fuzz-smoke.sh")
    for name in ("unit.mk", "Makefile", "CMakeLists.txt", "CMakePresets.json", "gates/fuzz-smoke.sh", "gates/run-tests.sh"):
        t2 = "\n".join(x for x in (rd(name) or "").splitlines() if not x.lstrip().startswith("#"))
        if re.search(r"detect_leaks=0|suppressions=|-fsanitize-recover|-fno-sanitize(?!-recover)|halt_on_error=0|ASAN_OPTIONS=[^\s]*detect_stack_use_after_return=0|-fsanitize-blacklist|-fsanitize-ignorelist", t2):
            fail("sanitizers", "%s weakens a sanitizer (leak detection off, a suppression, recovery or a blacklist)" % name)
    for need in ("-fsanitize=address,undefined", "-fno-sanitize-recover=all", "-fsanitize=thread", "-fsanitize=fuzzer,address,undefined"):
        if need not in CMAKEC:
            fail("sanitizers", "CMakeLists.txt lacks %s" % need)
    # no extra privilege for a sanitizer, a fuzzer or anything else
    for name in ("gates/in-toolchain.sh", "Makefile", "unit.mk"):
        t3 = "\n".join(x for x in (rd(name) or "").splitlines() if not x.lstrip().startswith("#"))
        if re.search(r"--privileged|--cap-add|seccomp=unconfined|--security-opt\s+(?!no-new-privileges)|SYS_PTRACE|--pid\s*=\s*host|--ipc|--net(?:work)?[ =]host", t3):
            fail("sanitizers", "%s adds a privilege to the container" % name)


@rule("dockerfile")
def _():
    df = rd("Dockerfile") or ""
    code = [x for x in df.splitlines() if not x.lstrip().startswith("#")]
    froms = [i for i, x in enumerate(code) if x.startswith("FROM ")]
    if len(froms) < 2:
        fail("dockerfile", "not multi-stage (build and runtime)")
    elif not code[froms[0]].startswith("FROM ${CLANG_IMAGE} AS build") or code[froms[-1]] != "FROM ${RUNTIME_IMAGE}":
        fail("dockerfile", "the stages are not FROM ${CLANG_IMAGE} AS build and FROM ${RUNTIME_IMAGE}")
    if not any(re.search(r"cmake --preset release\b", x) for x in code):
        fail("dockerfile", "the build does not use the release preset (hardening flags)")
    if not any("-DSVC_TESTS=OFF" in x for x in code):
        fail("dockerfile", "the build compiles the tests into the image build (-DSVC_TESTS=OFF is missing)")
    users = [x.split(None, 1)[1].strip() for x in code[froms[-1]:] if x.startswith("USER ")] if froms else []
    if not users or not re.fullmatch(r"(?!0)\d+(:\d+)?", users[-1]):
        fail("dockerfile", "the final stage does not end as a non-root numeric USER")
    for x in code:
        if re.match(r"ADD\s+https?://", x) or re.search(r"\b(?:curl|wget|apt-get|apt|pip|git clone)\b", x):
            fail("dockerfile", "the Dockerfile fetches from the network: %s" % x[:60])
    cp_i = [i for i, x in enumerate(code) if x.startswith("COPY gates/hardening-check.py")]
    build_i = [i for i, x in enumerate(code) if re.match(r"RUN cmake --preset release\b", x)]
    read_i = [i for i, x in enumerate(code) if x == "RUN python3 gates/hardening-check.py build/release/service build/release"]
    if not cp_i or not build_i or not read_i or not (cp_i[0] < build_i[0] < read_i[0]):
        fail("dockerfile", "the build stage does not READ the binary it ships (COPY gates/hardening-check.py, the release build, then RUN python3 gates/hardening-check.py build/release/service build/release)")
    if not any(x.startswith("STOPSIGNAL SIGTERM") for x in code):
        fail("dockerfile", "no STOPSIGNAL SIGTERM (the drain starts on SIGTERM)")
    if not any(x.startswith("ENTRYPOINT [") and "/app/service" in x for x in code):
        fail("dockerfile", "the entrypoint is not the built service binary")


def recipe_text(t):
    return "\n".join(RULESET.get(t, ([], []))[1])


@rule("targets")
def _():
    for t in ("check-fast", "verify", "preflight"):
        if t not in RULESET:
            fail("targets", "no `%s` target" % t)
    for t in ("mutation", "audit"):
        if t in RULESET:
            fail("targets", "a `%s` target exists but no such claim is made (README, Not provided)" % t)
    ver = RULESET.get("verify", ([], []))[0]
    for need in ("check-fast", "gcc-test", "tidy", "tidy-tests", "asan", "tsan", "hardening", "fuzz", "sbom", "image"):
        if need not in ver:
            fail("targets", "verify does not depend on %s" % need)
    cf = recipe_text("check-fast")
    m = re.search(r"\$\(MAKE\)[^\n]*? -C \$\(UNIT_DIR\) ([a-z -]+)", cf)
    steps = (m.group(1).split() if m else [])
    for need in ("toolchain", "fmt-check", "compile", "test", "architecture"):
        if need not in steps:
            fail("targets", "check-fast does not run %s" % need)
    if steps and steps != [s for s in ("toolchain", "fmt-check", "compile", "test", "architecture") if s in steps]:
        fail("targets", "check-fast runs its steps out of order (toolchain, fmt-check, compile, test, architecture)")
    if "preflight" not in RULESET.get("check-fast", ([], []))[0]:
        fail("targets", "check-fast does not depend on preflight")
    tt = recipe_text("tidy-tests")
    if "-p build/dev" not in tt or "-p build/fuzz" not in tt or '"^test "' not in tt or '"^fuzz-"' not in tt:
        fail("targets", "tidy-tests does not analyse the tests (-p build/dev) and the fuzz targets (-p build/fuzz) from their compile databases")
    if "--clean-first" not in recipe_text("compile"):
        fail("targets", "compile does not rebuild from clean: a stale object could hide a warning")
    for t, (_pre, rec) in RULESET.items():
        if t in ("preflight",) or t.startswith("."):
            continue
        if not rec or not re.fullmatch(r'@echo "%s: ok(?: \(.*\))?"' % re.escape(t), rec[-1]):
            fail("targets", "target %s does not end with its own `<target>: ok` line" % t)
        for r in rec:
            if r.startswith("-") or r.startswith("@-") or re.search(r"\|\|\s*(true|:)\s*$", r):
                fail("targets", "target %s has a recipe line that cannot fail: %s" % (t, r[:60]))


@rule("isolation")
def _():
    t = "\n".join(x for x in INTOOL.splitlines() if not x.lstrip().startswith("#"))
    for need, why in (("--network none", "cut the network"), ("--read-only", "a read-only root filesystem"), ("--cap-drop ALL", "drop every capability"),
                      ("no-new-privileges", "no new privileges"), ("--pids-limit", "bound the pids"), ("--cpus", "bound the cpus"), ("--memory", "bound the memory"),
                      ("--user", "run as a non-root user")):
        if need not in t:
            fail("isolation", "gates/in-toolchain.sh does not %s (%s)" % (why, need))
    if not re.search(r'--user "\$\{CPP_USER:-\$\(id -u\):\$\(id -g\)\}"', t):
        fail("isolation", "the container user is not the caller's uid:gid (or CPP_USER)")
    # the unit is mounted READ-ONLY; only build/ is writable; the one explicit fix mode adds src, tests and fuzz and nothing else
    if 'mounts=(-v "$unit:/work:ro" -v "$unit/build:/work/build")' not in t:
        fail("isolation", "gates/in-toolchain.sh does not mount the unit read-only with build/ as the one writable directory (a gate could rewrite sources or .git)")
    if re.search(r'-v\s+"?\$\{?unit\}?:/work"?(?!:ro)(?=\s|\)|$)', t) or re.search(r'-v\s+"\$unit:/work"', t):
        fail("isolation", "gates/in-toolchain.sh binds the unit read-write")
    if "for d in src tests fuzz; do" not in t or re.search(r'for d in [^;]*(?:\.git|gates|cmake|scripts|\.)[ ;]', t):
        fail("isolation", "the format-fix mode of gates/in-toolchain.sh mounts something other than src, tests and fuzz writable")
    if re.search(r"\btimeout\b[^\n]*\bdocker\b|docker\s+(?:rm|kill|stop|container\s+rm)\b|--cidfile|--rm=false|\bdocker\s+run\b[^\n]*\s-d\b", t):
        fail("isolation", "gates/in-toolchain.sh has an orphan-prone pattern (timeout docker run, removal by name, a cidfile or a detached run)")
    for tname, (_p, rec) in RULESET.items():
        if tname != "fmt" and any(re.search(r"--fix(?!tures)", r) or "IN_TOOLCHAIN_FIX" in r for r in rec):
            fail("isolation", "target %s uses --fix: only fmt may rewrite sources" % tname)
    if not any("gates/in-toolchain.sh --fix clang" in r for r in RULESET.get("fmt", ([], []))[1]):
        fail("isolation", "the fmt target does not run in the explicit fix mode (gates/in-toolchain.sh --fix clang)")
    # the writable mount sources are real directories of the unit (a committed `build -> .` would hand the repository to the image),
    # and the fix mode is an argument, never an environment variable
    for tok in ('real_dir() {', '[ -L "$unit/$1" ]', 'pwd -P', 'real_dir build', 'real_dir "$d"', '[ -L "$unit/build" ]', 'resolves outside the unit',
                '[ "${1:-}" = "--fix" ]', '[ -z "${IN_TOOLCHAIN_FIX+x}" ]'):
        if tok not in t:
            fail("isolation", "gates/in-toolchain.sh lacks %s (symlinked writable mounts, fix mode only as an argument)" % tok)
    if re.search(r"\$\{?IN_TOOLCHAIN_FIX:", t):
        fail("isolation", "gates/in-toolchain.sh reads IN_TOOLCHAIN_FIX as a mode switch")
    if "--network none" not in recipe_text("image"):
        fail("isolation", "the image build does not run with --network none")
    # every compiler, analyser or CMake call of the Makefiles goes through the image
    for name, text in (("Makefile", MAKE), ("unit.mk", UMK)):
        for ln in text.splitlines():
            if not ln.startswith("\t") or ln.lstrip("\t").startswith(("@echo", "docker build", "$(UNIT_DIR)gates/unit-check.sh")):
                continue
            body = ln.lstrip("\t").lstrip("@")
            if re.match(r"(?:IN_TOOLCHAIN_ENV=\S+ )?\$\((?:CLANG|GCC)\) |\$\(UNIT_DIR\)gates/in-toolchain\.sh --fix clang ", body) or body.startswith("$(MAKE) "):
                continue
            fail("isolation", "%s: a recipe line runs outside the toolchain image: %s" % (name, body[:70]))
    for f in ("gates/in-toolchain.sh",):
        if re.search(r"\bsudo\b|docker (?:exec|cp|commit)\b", t):
            fail("isolation", "%s uses sudo or docker exec/cp/commit" % f)


@rule("tests-judged")
def _():
    rt = "\n".join(x for x in (rd("gates/run-tests.sh") or "").splitlines() if not x.lstrip().startswith("#"))
    if "'^tests: [1-9][0-9]* run, 0 failed, 0 skipped$'" not in rt:
        fail("tests-judged", "gates/run-tests.sh does not require the runner's summary `N run, 0 failed, 0 skipped` with N >= 1")
    if '[ "$rc" -ne 0 ]' not in rt:
        fail("tests-judged", "gates/run-tests.sh does not fail on a non-zero exit")
    m = re.search(r'return \((.*?)\) \? 0 : 1;', strip_cpp(rd("tests/main.cpp") or ""), re.S)
    if not m or not all(x in m.group(1) for x in ("run > 0", "failed == 0", "skipped == 0")):
        fail("tests-judged", "tests/main.cpp does not exit non-zero for zero tests, a failure or a skipped test")
    if 'std::printf("tests: %d run, %d failed, %d skipped\\n"' not in (rd("tests/main.cpp") or ""):
        fail("tests-judged", "tests/main.cpp does not print the summary line gates/run-tests.sh reads")
    for t in ("test", "asan", "tsan"):
        if "gates/run-tests.sh" not in recipe_text(t):
            fail("tests-judged", "the %s target does not judge its run through gates/run-tests.sh" % t)
    g = "\n".join(x for x in (rd("gates/gcc-leg.sh") or "").splitlines() if not x.lstrip().startswith("#"))
    if "tests: [1-9][0-9]* run, 0 failed, 0 skipped" not in g:
        fail("tests-judged", "gates/gcc-leg.sh does not judge the run by the summary line")


def raw(p):
    return rd(p) or ""


@rule("suppressions")
def _():
    for p in src_files("src", "tests", "fuzz"):
        t = raw(p)
        if re.search(r"#\s*pragma\s+(?:GCC|clang)\s+diagnostic|#\s*pragma\s+warning|no_sanitize|__attribute__\s*\(\(\s*(?:optimize|no_)", strip_cpp(t, True)) or re.search(r"clang-format\s+off|clang-tidy\s+off", t):
            fail("suppressions", "%s suppresses a diagnostic, a sanitizer or the formatter" % p)
        for m in re.finditer(r"NOLINT\w*(?!\w)(\()?", t):
            if m.group(0).startswith(("NOLINTBEGIN", "NOLINTEND")):
                fail("suppressions", "%s uses a blanket NOLINTBEGIN/NOLINTEND region" % p)
            elif not m.group(1):
                fail("suppressions", "%s has a NOLINT that names no check" % p)
        # production code never switches a TEST SEAM on: the seams are assigned by tests only
        if re.search(r"(?:\.|->)\s*(?:accept_fn|probe_consume_fn|on_probe_begin|on_admission_gap)\s*=(?!=)", strip_cpp(t)) and p.startswith("src/"):
            fail("suppressions", "%s assigns a test seam (accept_fn, probe_consume_fn, on_probe_begin, on_admission_gap): only tests may" % p)
        if p.startswith(("src/core/", "src/orchestration/")) and "NOLINT" in t:
            fail("suppressions", "%s is a pure zone and may not suppress a tidy check" % p)
    for p in ALL:
        if re.search(r"(?:suppress|blacklist|ignorelist|\.supp)", os.path.basename(p), re.I):
            fail("suppressions", "%s is a suppression file" % p)


CORE_STD = {"cstddef", "cstdint", "string", "string_view", "expected", "limits", "utility", "type_traits", "algorithm", "array", "span", "optional"}
ORCH_STD = CORE_STD | {"atomic", "deque", "functional", "mutex", "unordered_set", "vector", "charconv", "cstdint"}


@rule("zones")
def _():
    for z in ZONES:
        fs = [p for p in ALL if p.startswith("src/%s/" % z)]
        if not any(p.endswith(".cpp") for p in fs) or not any(p.endswith(".hpp") for p in fs):
            fail("zones", "src/%s has no .cpp or no .hpp" % z)
    inc = re.compile(r'^\s*#\s*include\s*([<"])([^>"]+)[>"]', re.M)
    for p in src_files("src"):
        z = p.split("/")[1]
        code = strip_cpp(raw(p), True)
        if p != "src/shell/main.cpp" and not re.search(r"^namespace service::%s \{" % z, code, re.M):
            fail("zones", "%s does not open namespace service::%s" % (p, z))
        for m in inc.finditer(code):
            kind, name = m.group(1), m.group(2)
            if z == "core":
                if (kind == "<" and name not in CORE_STD) or (kind == '"' and not name.startswith("core/")):
                    fail("zones", "%s (core) includes %s%s: only core/ and %s" % (p, kind, name, ", ".join(sorted(CORE_STD))))
            elif z == "orchestration":
                if (kind == "<" and name not in ORCH_STD) or (kind == '"' and not name.startswith(("core/", "orchestration/"))):
                    fail("zones", "%s (orchestration) includes %s%s: no shell, no POSIX, no clock, no IO" % (p, kind, name))
        code2 = strip_cpp(raw(p))
        if z in ("core", "orchestration"):
            for pat, what in ((r"\bthread_local\b", "thread_local"), (r"\bvolatile\b", "volatile"), (r'\bextern\b', "extern"), (r"\bstd::(?:cout|cerr|cin|ifstream|ofstream|chrono|random_device|thread)\b", "an impure std name"),
                              (r"\bgetenv\b|\bsystem\s*\(|\brand\s*\(|\btime\s*\(", "an impure C call")):
                if re.search(pat, code2):
                    fail("zones", "%s (%s) uses %s" % (p, z, what))
        if z == "core" and re.search(r"\b(?:mutable|std::(?:atomic|mutex|lock_guard|function)|virtual)\b", code2):
            fail("zones", "%s (core) holds mutable state, a lock, an atomic, a callback or a virtual" % p)
        if z in ("core", "orchestration") and re.search(r"\b(?:new|delete|malloc|free|throw|try|catch)\b", re.sub(r"=\s*delete\b", "", code2)):
            fail("zones", "%s (%s) uses raw new/delete, malloc/free or exceptions" % (p, z))


@rule("arch-test")
def _():
    import ast
    ac = raw("gates/arch-check.py")
    m = re.search(r"^ALLOWED_STD = (\{.*?\})$", ac, re.S | re.M)
    if not m:
        fail("arch-test", "gates/arch-check.py has no ALLOWED_STD set"); return
    allowed = ast.literal_eval(m.group(1))
    for bad in ("chrono", "random", "thread", "fstream", "iostream", "cstdio", "cstdlib", "mutex", "atomic", "ctime", "unistd.h", "filesystem", "condition_variable"):
        if bad in allowed:
            fail("arch-test", "ALLOWED_STD allows the impure header <%s>" % bad)
    if not allowed <= CORE_STD | {"compare", "concepts"}:
        fail("arch-test", "ALLOWED_STD allows a header the zones rule does not: %s" % ", ".join(sorted(allowed - CORE_STD - {"compare", "concepts"})))
    for fn in ("def check_includes", "def check_source", "def check_symbols", "def analyse", "def core_units"):
        if fn not in ac:
            fail("arch-test", "gates/arch-check.py has no %s" % fn)
    am = re.search(r"def analyse\(tu, where\):\n((?:    .*\n)+)", ac)
    if not am or [x.strip() for x in am.group(1).splitlines()] != ["check_includes(tu, where)", "check_source(tu, where)", "check_symbols(tu, where)"]:
        fail("arch-test", "gates/arch-check.py: analyse does not run the include, the source and the symbol checks")
    for tok in ('"-H"', "-fsyntax-only", '"nm"', "WRITABLE_DATA", "src/core/", "cmake/sources.txt", "tests/archfixtures"):
        if tok not in ac:
            fail("arch-test", "gates/arch-check.py does not use %s" % tok)
    um = re.search(r"^UNDEFINED = re\.compile\((.*?)\)\nALLOWED_UNDEFINED", ac, re.S | re.M)
    for sym in ("getenv", "clock_gettime", "pthread_", "rand", "time", "__cxa_throw", "puts", "exit", "std::(?:thread"):
        if not um or sym not in um.group(1):
            fail("arch-test", "the forbidden-symbol pattern does not name %s" % sym)
    if "-std=c++23" not in ac:
        fail("arch-test", "gates/arch-check.py does not compile with -std=c++23")
    for name, want in FIXTURES.items():
        t = raw("tests/archfixtures/%s/bad.cpp" % name)
        first = t.splitlines()[0] if t else ""
        if first != "// expect: " + want:
            fail("arch-test", "fixture %s does not start with `// expect: %s`" % (name, want))
    clean = raw("tests/archfixtures/clean/bad.cpp")
    if re.search(r"#\s*include\s*<(?:chrono|random|thread|fstream|iostream|cstdio|cstdlib|unistd\.h)>|getenv|\bnew\b|\bthrow\b", clean):
        fail("arch-test", "the clean control is not clean")
    if "include:" not in "".join(FIXTURES.values()) or sum(1 for v in FIXTURES.values() if v.startswith("symbol:")) < 6:
        fail("arch-test", "too few planted-violation fixtures")
    a = recipe_text("architecture")
    if not re.search(r"gates/arch-check\.py\n", a + "\n") or "gates/arch-check.py --fixtures" not in a:
        fail("arch-test", "the architecture target does not run arch-check.py both on the core and with --fixtures")


@rule("env-one-place")
def _():
    pat = re.compile(r"\b(?:getenv|secure_getenv|setenv|putenv|environ|unsetenv)\b")
    for p in src_files("src", "fuzz"):
        code = strip_cpp(raw(p))
        n = len(pat.findall(code))
        if p == "src/shell/config.cpp":
            if n != 1:
                fail("env-one-place", "src/shell/config.cpp must call getenv exactly once (it does %d times)" % n)
        elif n:
            fail("env-one-place", "%s reads the environment: only src/shell/config.cpp may" % p)
    cfg = strip_cpp(raw("src/shell/config.cpp"))
    for var in ("SVC_PROBE_HOST", "SVC_PROBE_PORT", "SVC_HOST", "SVC_PORT", "SVC_REVISION", "SVC_DRAIN_MILLIS", "SVC_SHUTDOWN_MILLIS", "SVC_IDEMPOTENCY_WINDOW", "SVC_IO_TIMEOUT_MILLIS", "SVC_WORKERS", "SVC_JOURNAL_FILE"):
        if '"%s"' % var not in strip_cpp(raw("src/shell/config.cpp"), True):
            fail("env-one-place", "src/shell/config.cpp does not read %s" % var)
    if not re.search(r"int_in\(env, \"SVC_IDEMPOTENCY_WINDOW\", 100000, 1, 1000000\)", strip_cpp(raw("src/shell/config.cpp"), True)):
        fail("env-one-place", "SVC_IDEMPOTENCY_WINDOW is not validated as default 100000 within [1, 1000000]")
    if "kMaxWindow = 1'000'000" not in raw("src/orchestration/seen_window.hpp") or "kDefaultWindow = 100'000" not in raw("src/orchestration/seen_window.hpp"):
        fail("env-one-place", "the SeenWindow default and cap are not 100000 and 1000000")
    if not cfg:
        fail("env-one-place", "src/shell/config.cpp is missing")


@rule("endpoints")
def _():
    rt = strip_cpp(raw("src/shell/router.cpp"), True)
    for route in ("/healthz", "/readyz", "/metrics", "/balance", "/deposit", "/withdraw"):
        if 'path == "%s"' % route not in rt:
            fail("endpoints", "src/shell/router.cpp has no route %s" % route)
    m = re.search(r'path == "/readyz"\) \{(.*?)\n  \}\n  if \(path == "/balance"', rt, re.S)
    body = m.group(1) if m else ""
    i_dr, i_rf, i_rc = body.find("lifecycle_.draining.load()"), body.find("lifecycle_.recovery_failed.load()"), body.find("ledger_.recovered() ? text(200")
    if not m or not (0 <= i_dr < i_rf < i_rc):
        fail("endpoints", "/readyz does not test draining, then a failed recovery, then the POSITIVE recovered state (ledger_.recovered() ? 200 : 503)")
    if not re.search(r'const auto balance = ledger_\.balance\(\);\s*return balance \? text\(200, [^;]*: text\(503, "recovering', rt):
        fail("endpoints", "/balance does not answer 503 unless the ledger is recovered")
    if "ServiceError::NotRecovered" not in rt or 'return text(503, "recovering\\n");' not in rt:
        fail("endpoints", "a command before recovery is not answered 503")
    ls = strip_cpp(raw("src/orchestration/ledger_service.cpp"))
    am = re.search(r"LedgerService::apply\(.*?\{\n(.*?)\n\}\n", ls, re.S)
    first = am.group(1).split(";")[0:3] if am else []
    if not am or "if (!recovered())" not in am.group(1) or am.group(1).find("if (!recovered())") > am.group(1).find("store_"):
        fail("endpoints", "LedgerService::apply does not refuse with `if (!recovered())` before it touches the journal")
    mn = strip_cpp(raw("src/shell/main.cpp"), True)
    marks = ["config_from_environment()", "pthread_sigmask(SIG_BLOCK", "Server::start(options,", "ledger.recover(", "sigwait(&signals", "lifecycle.draining.store(true)", "->stop("]
    pos = [mn.find(x) for x in marks]
    if min(pos) < 0 or pos != sorted(pos):
        fail("endpoints", "src/shell/main.cpp does not run in the order: config, block signals, listener, recovery, sigwait, drain flag, stop (positions %s)" % pos)
    if "lifecycle.recovery_failed.store(true)" not in mn or "ledger.fail_recovery()" not in mn:
        fail("endpoints", "src/shell/main.cpp does not record a failed recovery (readiness false) and spend the recovery")
    sv = strip_cpp(raw("src/shell/server.cpp"), True)
    for tok in ("wait_fd(fd, POLLIN, deadline)", "options_.io_timeout", "MSG_NOSIGNAL", "SOCK_CLOEXEC", "Connection: close", "queue_limit", "shutdown(fd, SHUT_RDWR)", "EMFILE", "ENFILE", "ENOBUFS", "ENOMEM", "options_.accept_fn",
                "options_.on_accept_error", "intake_stopped_", "serve_probe", "reject_inline", "eventfd", "kProbePeek", "kMaxTriage", "in_triage_", "ProbeResult::Close", "closing = stopping_.load()", "std::this_thread::sleep_for(std::chrono::milliseconds(100))", "triage_loop", "probe_workers",
                "std::string_view(\"GET /healthz\")", "std::string_view(\"GET /readyz\")"):
        if tok not in sv:
            fail("endpoints", "src/shell/server.cpp lacks %s (timeouts, bounded queue, graceful cut)" % tok)
    # the triage cap counts EVERY connection still in triage (pending_ plus the thread's own batch): admission checks the shared counter,
    # and each of the four exits (probe, ordinary, thread exit, stop) decrements it
    if "while (held < kTriageHardCap) {" not in sv:
        fail("endpoints", "the accept loop does not admit to triage only while the shared counter of connections in triage is under kTriageHardCap")
    if "in_triage_.compare_exchange_weak(held, held + 1)" not in sv or re.search(r"in_triage_\.store\(", sv):
        fail("endpoints", "triage admission is not ONE atomic compare-exchange against the triage thread's fetch_sub (a load and a store would let a concurrent decrement be overwritten: the counter drifts up for good)")
    if "triage_peak_.compare_exchange_weak(peak, held)" not in sv or re.search(r"triage_peak_\.store\(", sv):
        fail("endpoints", "the triage peak is not raised with a compare-exchange maximum (updates would be lost)")
    if sv.count("in_triage_.fetch_sub(1);") < 4:
        fail("endpoints", "a way out of triage (probe, ordinary, the thread's exit, stop) does not decrement the triage counter: the cap would leak")
    if "if (got != n) {" not in sv or "return ProbeResult::Close;" not in sv:
        fail("endpoints", "serve_probe does not close a connection whose head was only partly consumed")
    if "closing = stopping_.load();" not in sv or "} else if (closing) {" not in sv:
        fail("endpoints", "enqueue_ordinary does not close a connection handed over after stop() (it would never be closed)")
    tri = re.search(r"void Server::triage_loop\(\) \{(.*?)\n\}\n", sv, re.S)
    if not tri or re.search(r"sleep_for|usleep|poll\(nullptr|send_all|\bsend\(|wait_fd|\brecv\(", tri.group(1)):
        fail("endpoints", "the triage thread has a blocking or polling-loop call (it must sleep in poll() until a connection, a socket or the earliest deadline)")
    prb = re.search(r"Server::ProbeResult Server::serve_probe\(int fd\) \{(.*?)\n\}\n", sv, re.S)
    if not prb or "wait_fd" in prb.group(1) or prb.group(1).count("MSG_DONTWAIT") < 2 or '"/healthz"' not in prb.group(1) or '"/readyz"' not in prb.group(1) \
            or "head_bytes" not in prb.group(1) or "content_length != 0" not in prb.group(1) or "query.empty()" not in prb.group(1):
        fail("endpoints", "serve_probe must never wait on the client and must serve only an exact GET /healthz or /readyz (no query, no body, nothing after the head)")
    cls = re.search(r"Server::Lane Server::classify\(int fd\) \{(.*?)\n\}\n", sv, re.S)
    if not cls or '"\\r\\n\\r\\n"' not in cls.group(1) or "Lane::Probe" not in cls.group(1) or "MSG_DONTWAIT" not in cls.group(1):
        fail("endpoints", "classify must call a connection a probe only when its complete head (the blank line) is already received")
    ph = re.search(r"probe_deadline\{(\d+)\}", strip_cpp(raw("src/shell/server.hpp"), True))
    if not ph or int(ph.group(1)) > 250:
        fail("endpoints", "the probe deadline is missing or above 250 ms")
    if "enqueue_ordinary(fd);  // not an exact probe" not in sv and "enqueue_ordinary(fd);" not in sv:
        fail("endpoints", "a connection refused by the probe lane does not go to the ordinary lane")
    if "ScopedTrace" not in rt or "trace_from_header(request.traceparent, ids_)" not in rt or "to_header(trace)" not in rt:
        fail("endpoints", "the router does not continue and return the traceparent")


@rule("recovery-rules")
def _():
    ls = strip_cpp(raw("src/orchestration/ledger_service.cpp"))
    m = re.search(r"LedgerService::recover\(.*?\{\n(.*?)\n\}\n\nvoid LedgerService::fail_recovery", ls, re.S)
    if not m:
        fail("recovery-rules", "LedgerService::recover is not found"); return
    body = m.group(1)
    if not re.search(r"state_\.load\(std::memory_order_acquire\) != State::Unrecovered\) \{\s*return std::unexpected\(RecoveryError::not_fresh\(\)\);", body):
        fail("recovery-rules", "recover does not refuse unless the state is Unrecovered (once only, never after a command, a failure or a first recovery)")
    if "rebuilt.decide(event, false)" not in body:
        fail("recovery-rules", "recover does not apply EVERY entry (decide(event, false)): the window must not decide a replay")
    if "candidate.replay(event.id)" not in body or "candidate.add(" in body:
        fail("recovery-rules", "recover does not put a re-seen id at its LAST occurrence (candidate.replay, never add)")
    if "RecoveryError::refused(index, event.id," not in body or body.find("State::Failed") < 0 or body.find("State::Failed") > body.find("RecoveryError::refused"):
        fail("recovery-rules", "a refused entry does not fail recovery with its index and id and mark the service Failed")
    if body.find("State::Recovered") < body.find("for (const core::Event"):
        fail("recovery-rules", "the service is marked Recovered before the loop over the journal")
    if "seen_ = std::move(candidate)" not in body or "ledger_ = rebuilt" not in body:
        fail("recovery-rules", "recover does not swap in the rebuilt state only after the whole journal was applied")
    sw = strip_cpp(raw("src/orchestration/seen_window.cpp"))
    mr = re.search(r"void SeenWindow::replay\(.*?\{\n(.*?)\n\}\n", sw, re.S)
    if not mr or mr.group(1).find("order_.erase") < 0 or mr.group(1).find("order_.erase") > mr.group(1).find("add(id)"):
        fail("recovery-rules", "SeenWindow::replay does not remove the id before adding it at the back")
    if "== State::Recovered" not in strip_cpp(raw("src/orchestration/ledger_service.hpp")):
        fail("recovery-rules", "LedgerService::recovered() is not the positive test `== State::Recovered`")
    if "bool seeded" not in strip_cpp(raw("src/shell/main.cpp")) and "ledger.recover(*journal)" not in strip_cpp(raw("src/shell/main.cpp")):
        fail("recovery-rules", "main does not recover from the journal")
    re_ = strip_cpp(raw("src/orchestration/recovery_error.cpp"), True)
    if "index" not in re_ or "id" not in re_ or re.search(r"amount", re_, re.I):
        fail("recovery-rules", "the recovery message must name the index and the id and never an amount")
    names = set(re.findall(r"^TEST\((\w+)\)", raw("tests/test_recovery.cpp") + raw("tests/test_journal.cpp"), re.M))
    for need in ("a_journal_entry_the_core_refuses_fails_recovery_naming_index_and_id_never_an_amount", "replay_applies_every_entry_regardless_of_the_window",
                 "a_re_seen_id_sits_at_its_last_occurrence_in_the_rebuilt_window", "recovery_runs_once", "recovery_after_a_command_is_refused_and_changes_nothing",
                 "nothing_is_served_before_recovery_has_succeeded", "a_failed_recovery_serves_nothing_and_readiness_stays_false",
                 "an_unknown_event_kind_in_the_journal_is_refused_on_replay", "a_duplicate_or_out_of_order_sequence_number_is_a_fault",
                 "a_malformed_record_is_a_fault", "a_second_recovery_after_a_failed_one_is_refused"):
        if need not in names:
            fail("recovery-rules", "the recovery test %s is missing" % need)
    jr = strip_cpp(raw("src/orchestration/journal.cpp"), True)
    for tok in ("repeats an earlier record", "skips a record", "does not have four fields", "has no newline", "event kind is unknown"):
        if tok not in jr:
            fail("recovery-rules", "the journal decoder does not refuse: %s" % tok)


@rule("exhaustive-kind")
def _():
    for p in src_files("src/core", "src/orchestration"):
        code = strip_cpp(raw(p))
        n = len(re.findall(r"\bdefault\s*:", code))
        if p == "src/core/ledger.cpp":
            if n != 1 or not re.search(r"default:\s*return std::unexpected\(DomainError::UnknownKind\);", code):
                fail("exhaustive-kind", "src/core/ledger.cpp must have exactly one `default:` and it must return UnknownKind (no default-to-withdrawal)")
        elif n:
            fail("exhaustive-kind", "%s has a `default:` branch: a switch over the closed enumerations is exhaustive without one" % p)
    lg = strip_cpp(raw("src/core/ledger.cpp"))
    if len(re.findall(r"switch \(event\.kind\)", lg)) != 2:
        fail("exhaustive-kind", "src/core/ledger.cpp does not switch over event.kind twice (the guard, then the arithmetic)")
    jr = strip_cpp(raw("src/orchestration/journal.cpp"), True)
    if not re.search(r'else \{\s*return fault\(record, "the event kind is unknown"\);', jr):
        fail("exhaustive-kind", "the journal decoder does not refuse an unknown event kind")
    for need in ("an_unknown_kind_is_refused_never_treated_as_a_withdrawal", ):
        if need not in raw("tests/test_core.cpp"):
            fail("exhaustive-kind", "test %s is missing" % need)
    if "an_unknown_kind_on_the_live_path_is_invalid_never_a_withdrawal" not in raw("tests/test_service.cpp"):
        fail("exhaustive-kind", "the live-path unknown kind test is missing")
    for p in src_files("src"):
        if re.search(r"\?\s*(?:core::)?Kind::Deposit\s*:\s*(?:core::)?Kind::Withdraw", strip_cpp(raw(p))) and p != "src/shell/router.cpp":
            fail("exhaustive-kind", "%s maps a condition to Deposit-or-Withdraw: a fallback kind must never be a withdrawal" % p)


@rule("http-limits")
def _():
    h = strip_cpp(raw("src/shell/http_parser.hpp"), True)
    caps = {"kMaxRequestLine": 8192, "kMaxHeadBytes": 16384, "kMaxHeaders": 64, "kMaxBodyBytes": 4096, "kMaxQuery": 1024}
    for k, cap in caps.items():
        m = re.search(r"inline constexpr std::size_t %s = (\d+);" % k, h)
        if not m:
            fail("http-limits", "src/shell/http_parser.hpp has no %s" % k)
        elif int(m.group(1)) > cap or int(m.group(1)) < 1:
            fail("http-limits", "%s is %s, above the cap %d" % (k, m.group(1), cap))
    c = strip_cpp(raw("src/shell/http_parser.cpp"), True)
    for status in ("405", "414", "431", "413", "501", "417", "505", "400"):
        if "err(%s," % status not in c:
            fail("http-limits", "the parser never answers %s" % status)
    for tok in ('iequals(name, "transfer-encoding")', "std::from_chars", "std::errc::result_out_of_range", 'method != "GET" && method != "POST"', "obsolete header folding"):
        if tok not in c:
            fail("http-limits", "src/shell/http_parser.cpp lacks %s" % tok)
    for p in src_files("src", "fuzz"):
        code = strip_cpp(raw(p))
        for fn in ("strcpy", "strcat", "sprintf", "vsprintf", "gets", "strncpy", "strncat", "atoi", "atol", "atoll", "atof", "strtol", "strtoul", "strtoll", "stoi", "stol", "stoll", "stoul", "scanf", "sscanf", "alloca", "memcpy"):
            if re.search(r"(?<![\w:])(?:std::)?%s\s*\(" % fn, code):
                fail("http-limits", "%s calls %s (unbounded or unchecked): use std::from_chars and std::string" % (p, fn))
    for f in ("fuzz/fuzz_http_parser.cpp", "fuzz/fuzz_journal.cpp"):
        if "LLVMFuzzerTestOneInput" not in raw(f):
            fail("http-limits", "%s has no libFuzzer entry point" % f)
    if "fuzz/corpus/** -text" not in raw(".gitattributes").splitlines():
        fail("http-limits", ".gitattributes does not mark fuzz/corpus/** as -text: an end-of-line conversion would turn the CRLF seeds into LF")
    for kind in ("http", "journal"):
        if len([p for p in ALL if p.startswith("fuzz/corpus/%s/" % kind)]) < 4:
            fail("http-limits", "fuzz/corpus/%s holds fewer than 4 seeds" % kind)


@rule("observability")
def _():
    metrics_src = strip_cpp(raw("src/shell/metrics.cpp"), True)
    for fname, kind in (("observability/spans.yaml", "span"), ("observability/emitted-metrics.yaml", "metric")):
        t = rd(fname)
        if t is None:
            fail("observability", "%s is missing" % fname); continue
        items, bad = parse_yaml_list(t)
        for b in bad:
            fail("observability", "%s: a line outside the manifest grammar: %s" % (fname, b))
        if not items:
            fail("observability", "%s declares nothing" % fname)
        seen = set()
        for it in items:
            nm = it["name"]
            if nm in seen:
                fail("observability", "%s declares %s twice" % (fname, nm))
            seen.add(nm)
            if kind == "metric":
                if not re.fullmatch(r"svc_[a-z0-9_]+", nm):
                    fail("observability", "metric name %r does not match svc_[a-z0-9_]+" % nm)
                if it.get("type") not in ("counter", "gauge"):
                    fail("observability", "metric %s has type %r, not counter or gauge" % (nm, it.get("type")))
                if not re.fullmatch(r"\[([a-z_]+(, [a-z_]+)*)?\]", it.get("labels", "")):
                    fail("observability", "metric %s labels are not a closed [a, b] list" % nm)
                if not re.search(r"\b%s\b" % re.escape(nm), metrics_src):
                    fail("observability", "metric %s is declared but src/shell/metrics.cpp does not emit it" % nm)
            else:
                if not re.fullmatch(r"svc\.[a-z_]+|http route", nm):
                    fail("observability", "span name %r does not match svc.<name> or `http route`" % nm)
                eb = it.get("emitted_by", "")
                if not eb or not isreg(os.path.join(d, eb)):
                    fail("observability", "span %s: emitted_by %r is not a file" % (nm, eb))
                elif ("http " if nm == "http route" else '"svc."') not in strip_cpp(raw(eb), True):
                    fail("observability", "span %s: %s does not create it" % (nm, eb))
    if "svc_build_info" not in raw("observability/emitted-metrics.yaml"):
        fail("observability", "svc_build_info is not declared")
    for tok in ("# TYPE svc_build_info gauge", "# TYPE svc_commands_total counter", "# TYPE svc_accept_errors_total counter", "# TYPE svc_triage_pending gauge", "# TYPE svc_ledger_balance_minor gauge"):
        if tok not in metrics_src:
            fail("observability", "src/shell/metrics.cpp does not expose %s" % tok)


def test_names_in(path):
    t = rd("tests/" + path)
    if t is None:
        return None
    return set(re.findall(r"^TEST\((\w+)\)", t, re.M))


@rule("production-yaml")
def _():
    if not re.search(r"^  language: cpp$", PROD, re.M):
        fail("production-yaml", "service.language is not cpp")
    ids = re.findall(r"^ {2,6}[a-z_]+: (test_[a-z_]+\.cpp)::(\w+)$", PROD, re.M)
    if len(ids) < 15:
        fail("production-yaml", "production.yaml cites %d tests, fewer than 15" % len(ids))
    for f, name in ids:
        names = test_names_in(f)
        if names is None:
            fail("production-yaml", "cited test file tests/%s does not exist" % f)
        elif name not in names:
            fail("production-yaml", "tests/%s has no TEST named %r" % (f, name))
    for g in ("cheap", "presubmit"):
        m = re.search(r'^  %s: "make ([a-z-]+)"$' % g, PROD, re.M)
        if not m or m.group(1) not in RULESET:
            fail("production-yaml", "gates.%s is not a make target of this unit" % g)
    for k in ("verified:", "implemented:", "driven:", "out_of_scope:", "gates:"):
        if k not in PROD:
            fail("production-yaml", "production.yaml lacks the %s section" % k)
    for m in re.finditer(r"^  [a-z_]+: (src/[^\s#()]+?)(?:#(\w+))?$", PROD, re.M):
        f = m.group(1)
        if not isreg(os.path.join(d, f)):
            fail("production-yaml", "driven path %s does not exist" % f)
        elif m.group(2) and m.group(2) not in raw(f):
            fail("production-yaml", "driven anchor %s is not in %s" % (m.group(2), f))
    if "dependency_audit" not in PROD or "no third-party source dependency" not in PROD:
        fail("production-yaml", "the dependency-audit decline is not recorded in out_of_scope")


@rule("test-sources")
def _():
    tests = [p for p in ALL if re.fullmatch(r"tests/test_[a-z_]+\.cpp", p)]
    names = []
    for p in tests:
        t = raw(p)
        code = strip_cpp(t)
        names += re.findall(r"^TEST\((\w+)\)", t, re.M)
        if not re.search(r"^TEST\(", t, re.M):
            fail("test-sources", "%s holds no TEST" % p)
        for pat, what in ((r"\b(?:exit|_exit|quick_exit|abort|system|fork|popen|execv\w*|raise|kill)\s*\(", "a process-ending or shell call"), (r"\bSKIP_TEST\b", "SKIP_TEST"),
                          (r"#\s*if\s+0\b|\bDISABLED_\w*", "disabled code"), (r"\brandom_device\b|\bsrand\b|(?<![\w:])rand\s*\(|\bsystem_clock\b|\btime\s*\(\s*(?:nullptr|NULL|0)", "a seed or input that is not the fixed one"),
                          (r"\bsignal\s*\(|\bsigaction\b", "a signal handler")):
            if re.search(pat, code):
                fail("test-sources", "%s uses %s" % (p, what))
    for n in set(names):
        if names.count(n) > 1:
            fail("test-sources", "TEST name %s is declared twice (a production.yaml citation would be ambiguous)" % n)
    if len(names) < 60:
        fail("test-sources", "only %d tests: the suite shrank below 60" % len(names))
    for p in ("tests/main.cpp", "tests/harness.hpp"):
        t = strip_cpp(raw(p))
        if re.search(r"\bexit\s*\(|\babort\s*\(", t):
            fail("test-sources", "%s exits or aborts outside the summary" % p)
    if "(seed %llu)" not in raw("tests/main.cpp") or '"TEST_SEED"' not in raw("tests/main.cpp"):
        fail("test-sources", "tests/main.cpp does not print the fixed seed on a failure or lets no one replay it (TEST_SEED)")
    if not re.search(r"std::uint64_t seed\(\)", raw("tests/harness.hpp")) or "20260101ULL" not in raw("tests/main.cpp"):
        fail("test-sources", "the randomized tests have no fixed default seed")
    for p in ("tests/test_properties.cpp", "tests/test_journal.cpp", "tests/test_http_parser.cpp"):
        if "std::mt19937_64 rng(testing::seed())" not in raw(p):
            fail("test-sources", "%s does not seed its generator with testing::seed()" % p)
    # the probe-lane tests assert the LANE (which worker took each connection), not a clock bound
    ts = strip_cpp(raw("tests/test_server.cpp"))  # comments and string literals blanked: a commented-out or quoted assertion does not count
    for tname in ("a_silent_or_half_sent_connection_stalls_neither_accepting_nor_the_next_probe",
                  "probes_answer_while_every_worker_and_the_queue_are_held_by_slow_clients",
                  "connections_that_send_a_probe_prefix_and_stall_do_not_starve_a_real_probe"):
        tm = re.search(r"TEST\(%s\) \{(.*?)\n\}\n" % tname, ts, re.S)
        body = tm.group(1) if tm else ""
        if not re.search(r"CHECK_EQ\(app\.server->probe_lane_taken\(\), taken0 \+ \d+\);", body) or \
                not re.search(r"CHECK_EQ\(app\.server->probe_lane_answered\(\), answered0 \+ \d+\);", body):
            fail("test-sources", "%s does not assert the lane in its body (CHECK_EQ of probe_lane_answered and probe_lane_taken deltas): a clock bound lets a stalled probe worker pass" % tname)
    if "the_window_rebuilt_by_recovery_equals_the_live_window" not in names:
        fail("test-sources", "the property that the recovered window equals the live window is missing")


@rule("workflow-paths")
def _():
    if not WF:
        fail("workflow-paths", "the workflow is missing"); return
    if re.search(r"^\s*schedule:|\bcron:", WF, re.M):
        fail("workflow-paths", "the workflow defines a schedule")
    if re.search(r"pull_request_target|secrets\.", WF):
        fail("workflow-paths", "the workflow uses pull_request_target or a secret")
    if not re.search(r"^permissions:\n  contents: read$", WF, re.M):
        fail("workflow-paths", "the workflow token is not `permissions: contents: read`")
    for u in re.findall(r"uses:\s*(\S+)", WF):
        if not re.fullmatch(r"[\w./-]+@[0-9a-f]{40}", u):
            fail("workflow-paths", "action %s is not pinned to a 40-hex commit" % u)
    sets = {}
    for trig in ("pull_request", "push"):
        m = re.search(r"^  %s:\n(?:    branches:[^\n]*\n)?    paths:\n((?:      - \"[^\"]+\"\n)+)" % trig, WF, re.M)
        sets[trig] = re.findall(r'"([^"]+)"', m.group(1)) if m else None
        if sets[trig] is None:
            fail("workflow-paths", "the %s trigger has no paths filter (an unrelated change would run it)" % trig)
    if None not in sets.values() and sorted(sets["pull_request"]) != sorted(sets["push"]):
        fail("workflow-paths", "the pull_request and push path filters differ")
    cover = ["CMakeLists.txt", "CMakePresets.json", "cmake/**", ".clang-format", ".clang-tidy", "Makefile", "unit.mk", "Dockerfile", "image.lock", "production.yaml",
             ".dockerignore", ".editorconfig", ".gitignore", "src/**", "tests/**", "fuzz/**", "gates/**", "observability/**", "security/**", ".github/workflows/cpp-unit.yml"]
    for trig, ps in sets.items():
        for c in cover:
            if ps is not None and c not in ps:
                fail("workflow-paths", "the %s path filter does not cover %s" % (trig, c))
    wf_code = "\n".join(x for x in WF.splitlines() if not x.lstrip().startswith("#"))
    if not re.search(r"^\s+(?:- )?run: make verify$", wf_code, re.M):
        fail("workflow-paths", "the workflow never runs `make verify`")
    jm = re.search(r"^jobs:\n((?:(?:  .*)?\n)*)", WF, re.M)
    jobs = re.findall(r"^  ([A-Za-z0-9_-]+):\s*$", jm.group(1), re.M) if jm else []
    if "make check-fast" in wf_code or len(jobs) != 1:
        fail("workflow-paths", "the workflow must be ONE job running `make verify` (which includes check-fast), not a second cold runner")
    mt = re.search(r"^    timeout-minutes: (\d+)$", WF, re.M)
    if not mt or int(mt.group(1)) > 25:
        fail("workflow-paths", "the job has no timeout-minutes, or one above 25")
    cm = re.search(r"uses: actions/cache@[0-9a-f]{40}[^\n]*\n        with:\n          path: \|\n((?:            [^\n]+\n)+)          key: ([^\n]+)\n", WF)
    if not cm:
        fail("workflow-paths", "the workflow has no actions/cache step with a path list and a key")
    else:
        if not re.search(r"/build$", cm.group(1), re.M):
            fail("workflow-paths", "the cache does not hold build")
        for need in ("CMakeLists.txt", "image.lock", "cmake/", "src/", "tests/"):
            if need not in cm.group(2):
                fail("workflow-paths", "the cache key does not hash %s (a cache keyed on anything but the content could serve stale objects)" % need)
    if "workflow_call" not in WF or not re.search(r"workflow_call:\n    inputs:\n      working-directory:\n", WF):
        fail("workflow-paths", "the workflow cannot be called with a working-directory")


@rule("gate-copy")
def _():
    mod = os.path.join(here, "scripts", "service-cpp-check.sh")
    cp = os.path.join(d, "gates", "unit-check.sh")
    if isreg(mod) and isreg(cp) and os.path.realpath(mod) != os.path.realpath(cp):
        if open(mod, "rb").read() != open(cp, "rb").read():
            fail("gate-copy", "gates/unit-check.sh differs from scripts/service-cpp-check.sh")
    if isreg(cp) and not os.access(cp, os.X_OK):
        fail("gate-copy", "gates/unit-check.sh is not executable")
    for g in GATES:
        full = os.path.join(d, g)
        if isreg(full) and not os.access(full, os.X_OK):
            fail("gate-copy", "%s is not executable" % g)


@rule("service-name")
def _():
    m = re.search(r"^service:\n  name: (\S+)$", PROD, re.M)
    if not m or not re.fullmatch(r"<SERVICE>|[a-z][a-z0-9-]{0,39}", m.group(1)):
        fail("service-name", "production.yaml service.name is not the <SERVICE> slot or lower kebab-case")
    if not re.search(r"^project\(service LANGUAGES CXX\)$", CMAKEC, re.M):
        fail("service-name", "CMakeLists.txt project is not `service` (the zones are namespace service::*)")


@rule("manifest")
def _():
    if not manifest:
        return
    mp = os.path.join(here, "module.json")
    if not isreg(mp):
        fail("manifest", "module.json is missing"); return
    m = json.load(open(mp))
    if m.get("id") != os.path.basename(here):
        fail("manifest", "module.json id %r is not the directory name" % m.get("id"))
    if (m.get("unit") or {}).get("language") != "cpp":
        fail("manifest", "module.json unit.language is not cpp")
    placement = m.get("placement", {})
    for p in ALL:
        if p.endswith("/"):
            continue
        if not any(fnmatch.fnmatchcase(p, g) or (g.endswith("/**") and p.startswith(g[:-2])) for g in placement):
            fail("manifest", "template file %s matches no placement glob" % p)
    for g, z in placement.items():
        if z not in ("unit", "root"):
            fail("manifest", "placement %s has zone %r" % (g, z))
    for ex in ("**/build/**", "**/.cache/**"):
        if ex not in m.get("exclude", []):
            fail("manifest", "module.json does not exclude %s" % ex)


@rule("self-count")
def _():
    for r in RULES:
        if r != "self-count" and r not in RAN_END:
            fail("self-count", "rule %s did not run to its end" % r)


fails_out = list(fails)
for line in fails_out:
    print(line)
print("service-cpp-check: ok" if not fails_out else "service-cpp-check: FAIL %d" % len(fails_out))
sys.exit(0 if not fails_out else 1)
PYEOF
