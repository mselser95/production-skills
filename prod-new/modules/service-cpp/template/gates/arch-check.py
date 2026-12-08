#!/usr/bin/env python3
"""arch-check.py [--fixtures]: the architecture rule for the pure core, judged on what the COMPILER saw.

Run inside the toolchain image (CXX from the environment, default c++; nm from binutils). For every core translation
unit (cmake/sources.txt, role `core`) it checks three independent things:
  include   the compiler's own header list (-H) says which file includes which: every file of src/core/ may include only
            other core files and the standard headers on ALLOWED_STD; anything else (an orchestration or shell header,
            <chrono>, <random>, <thread>, <fstream>, <iostream>, <cstdio>, <cstdlib>, <unistd.h>, <mutex> ...) is a finding
  source    the source text (comments and string literals blanked) holds no raw `new`/`delete`, no malloc family, no
            `throw`/`try`/`catch` (domain errors are std::expected values) and no getenv
  symbol    nm on the compiled object: no undefined symbol of a clock, a random source, the environment, a thread or lock
            primitive, IO, a process call or an exception throw (std::__throw_* from the standard library's own failure
            paths are allowed), and no writable or weak data symbol (global mutable state, function-local statics)
`--fixtures` runs the same analysis over tests/archfixtures/<name>/bad.cpp, each of which declares `// expect: kind:detail`
(or `// expect: none` for the clean control) and must produce exactly that kind of finding, or none.
WHAT IT CANNOT CATCH: an impure effect reached through an allowed header's inline code that the optimiser removed or that
is spelled with inline assembly or a raw syscall number; a function-pointer or virtual call into impure code handed to
the core from outside (the core has no such parameter by rule, and no virtual); behaviour that is merely wrong; code
the build does not list in cmake/sources.txt (the module check refuses an unlisted source).
Prints `FAIL <kind>: <where>: <detail>` per finding and `arch-check: ok|FAIL n`.
"""
import os
import re
import subprocess
import sys
import tempfile

ALLOWED_STD = {"cstdint", "cstddef", "string", "string_view", "expected", "limits", "utility", "type_traits",
               "algorithm", "array", "span", "optional", "compare", "concepts"}
CXX = os.environ.get("CXX", "c++")
FLAGS = ["-std=c++23", "-O1", "-Isrc"]

UNDEFINED = re.compile(
    r"^(?:time|clock|clock_gettime|gettimeofday|timespec_get|localtime\w*|gmtime\w*|mktime|strftime|nanosleep|usleep|sleep"
    r"|rand|srand|random|srandom|drand48|lrand48|mrand48|getrandom|arc4random\w*"
    r"|getenv|secure_getenv|setenv|putenv|environ"
    r"|pthread_\w+|__pthread\w*|__gthrw\w*|sem_\w+|pthread"
    r"|printf|fprintf|vprintf|vfprintf|puts|fputs|putchar|putc|fputc|fwrite|fread|fopen|fclose|fflush|scanf|fgets|getc|getchar"
    r"|open|openat|read|write|close|socket|connect|accept|send|recv|poll|select|fork|execve?|execvp|system|popen|exit|_exit"
    r"|__cxa_throw|__cxa_allocate_exception|__cxa_begin_catch|__cxa_rethrow|_Unwind_RaiseException"
    r"|std::(?:thread|mutex|recursive_mutex|timed_mutex|shared_mutex|condition_variable\w*|this_thread::\w+|chrono::\w+|random_device"
    r"|(?:basic_)?(?:i|o)?fstream\w*|ios_base::Init|cout|cerr|clog|cin|basic_ostream\S*|basic_istream\S*|locale\S*))\b")
ALLOWED_UNDEFINED = re.compile(r"^std::__throw_\w+")
WRITABLE_DATA = set("bBdDsSuUvVgGiI") - {"U"}  # nm type letters of writable or weak object symbols (U is undefined, handled apart)

findings = []


def find(kind, where, detail):
    findings.append((kind, "%s: %s" % (where, detail)))


def blank(src):
    """Source with comments and string/char literal contents replaced by spaces (newlines kept)."""
    out, i, n = [], 0, len(src)
    while i < n:
        two = src[i:i + 2]
        if two == "//":
            j = src.find("\n", i); j = n if j < 0 else j
            out.append(" " * (j - i)); i = j
        elif two == "/*":
            j = src.find("*/", i + 2); j = n if j < 0 else j + 2
            out.append(re.sub(r"[^\n]", " ", src[i:j])); i = j
        elif src.startswith('R"', i):
            m = re.match(r'R"([^(\s]*)\(', src[i:])
            if m:
                end = src.find(")" + m.group(1) + '"', i)
                end = n if end < 0 else end + len(m.group(1)) + 2
                out.append(re.sub(r"[^\n]", " ", src[i:end])); i = end
            else:
                out.append(src[i]); i += 1
        elif src[i] in "\"'":
            q, j = src[i], i + 1
            while j < n and src[j] != q:
                j += 2 if src[j] == "\\" else 1
            out.append(q + " " * max(0, j - i - 1) + q); i = j + 1
        else:
            out.append(src[i]); i += 1
    return "".join(out)


def std_name(path):
    return re.sub(r"^.*/include/(?:c\+\+/[^/]+/)?(?:[a-z0-9_]+-linux-gnu/)?", "", path)


def check_includes(tu, where):
    r = subprocess.run([CXX, *FLAGS, "-H", "-fsyntax-only", tu], capture_output=True, text=True)
    if r.returncode != 0:
        find("compile", where, "does not compile: " + r.stderr.strip().splitlines()[-1][:100] if r.stderr.strip() else "does not compile")
        return
    stack = [tu]
    for line in r.stderr.splitlines():
        m = re.match(r"^(\.+) (\S+)$", line)
        if not m:
            continue
        depth, path = len(m.group(1)), os.path.normpath(m.group(2))
        stack = stack[:depth] + [path]
        parent = stack[depth - 1]
        if not (parent == os.path.normpath(tu) or parent.startswith("src/core/")):
            continue
        if path.startswith("src/core/"):
            continue
        name = path[4:] if path.startswith("src/") else std_name(path)
        if name not in ALLOWED_STD:
            find("include", where, "%s includes %s (not a core file or an allowed standard header)" % (os.path.relpath(parent), name))


def check_source(tu, where):
    with open(tu, encoding="utf-8") as f:
        code = blank(f.read())
    for pat, what in ((r"\bnew\b", "raw new"), (r"\bdelete\b", "raw delete"), (r"\b(?:malloc|calloc|realloc|free|aligned_alloc)\s*\(", "malloc family"),
                      (r"\bthrow\b", "throw"), (r"\btry\b", "try"), (r"\bcatch\b", "catch"), (r"\bgetenv\b", "getenv")):
        for m in re.finditer(pat, code):
            find("source", where, "%s at line %d" % (what, code.count("\n", 0, m.start()) + 1))


def check_symbols(tu, where):
    with tempfile.TemporaryDirectory() as tmp:
        obj = os.path.join(tmp, "x.o")
        r = subprocess.run([CXX, *FLAGS, "-c", tu, "-o", obj], capture_output=True, text=True)
        if r.returncode != 0:
            find("compile", where, "does not compile")
            return
        out = subprocess.run(["nm", "-C", obj], capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        m = re.match(r"^(?:[0-9a-f]+ )?\s*(\w) (.+)$", line)
        if not m:
            continue
        typ, sym = m.group(1), m.group(2)
        if typ in ("U", "w"):
            base = re.sub(r"\(.*$", "", sym)
            if UNDEFINED.match(base) and not ALLOWED_UNDEFINED.match(base):
                find("symbol", where, "undefined symbol %s (impure import)" % sym[:60])
        elif typ in WRITABLE_DATA:
            find("data", where, "writable or weak data symbol %s (global mutable state)" % sym[:60])


def analyse(tu, where):
    check_includes(tu, where)
    check_source(tu, where)
    check_symbols(tu, where)


def core_units():
    out = []
    with open("cmake/sources.txt", encoding="utf-8") as f:
        for line in f:
            m = re.match(r"^core (\S+)$", line.strip())
            if m:
                out.append(m.group(1))
    return out


def main():
    fixtures = "--fixtures" in sys.argv[1:]
    bad = 0
    if not fixtures:
        units = core_units()
        if not units:
            print("FAIL core: cmake/sources.txt lists no core unit")
            print("arch-check: FAIL 1")
            return 1
        for tu in units:
            analyse(tu, tu)
    else:
        root = "tests/archfixtures"
        names = sorted(d for d in os.listdir(root) if os.path.isfile(os.path.join(root, d, "bad.cpp")))
        if not names:
            print("FAIL fixtures: tests/archfixtures holds no fixture")
            print("arch-check: FAIL 1")
            return 1
        for name in names:
            tu = os.path.join(root, name, "bad.cpp")
            with open(tu, encoding="utf-8") as f:
                m = re.match(r"^// expect: (\S+)$", f.readline().strip())
            if not m:
                print("FAIL fixture: %s has no `// expect:` first line" % name)
                bad += 1
                continue
            before = len(findings)
            analyse(tu, name)
            got = ["%s:%s" % (k, d) for k, d in findings[before:]]
            del findings[before:]
            want = m.group(1)
            if want == "none":
                if got:
                    print("FAIL fixture: %s is the clean control but was flagged: %s" % (name, got[0][:120])); bad += 1
            elif not any(g.startswith(want.split(":")[0] + ":") and (":" not in want or want.split(":", 1)[1] in g) for g in got):
                print("FAIL fixture: %s expected %s, got %s" % (name, want, got[:2])); bad += 1
        print("arch-check: %s (%d fixtures)" % ("ok" if not bad else "FAIL %d" % bad, len(names)))
        return 1 if bad else 0
    for kind, detail in findings:
        print("FAIL %s: %s" % (kind, detail))
    print("arch-check: %s" % ("ok" if not findings else "FAIL %d" % len(findings)))
    return 1 if findings else 0


sys.exit(main())
