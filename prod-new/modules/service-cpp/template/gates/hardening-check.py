#!/usr/bin/env python3
"""hardening-check.py BINARY BUILD_DIR: verifies the hardening of the BUILT binary (readelf, not the flags file).

Run inside the toolchain image (readelf is binutils). Prints `FAIL <check>: <why>` per defect and
`hardening-check: ok|FAIL n`. The checks and what proves each:
  pie             ELF type DYN and DT_FLAGS_1 PIE
  relro           a GNU_RELRO segment AND BIND_NOW (DT_FLAGS BIND_NOW or DT_FLAGS_1 NOW): full RELRO
  nx-stack        the GNU_STACK segment is not executable
  stack-protector the binary imports __stack_chk_fail
  fortify         the binary imports at least one __*_chk function (_FORTIFY_SOURCE took effect on a real call)
  branch          aarch64: GNU properties BTI and PAC (-mbranch-protection=standard); x86_64: IBT and SHSTK (-fcf-protection=full)
  stack-clash     compile_commands.json: every translation unit carries -fstack-clash-protection (NOT visible in the ELF;
                  this is the one check that reads the flags, not the binary)
  flags           compile_commands.json: every TU of the binary carries -D_FORTIFY_SOURCE=3, -D_GLIBCXX_ASSERTIONS,
                  -fstack-protector-strong, -fPIE and -ftrivial-auto-var-init=zero (none of the last two leaves a mark in the ELF)
  cfi             NOT provided: Clang CFI needs -flto and a hidden-visibility link; stated in the README, not claimed here
"""
import json
import os
import re
import subprocess
import sys

binary, build = sys.argv[1], sys.argv[2]
fails = []


def fail(check, why):
    fails.append("FAIL %s: %s" % (check, why))


def readelf(*args):
    return subprocess.run(["readelf", "-W", *args, binary], capture_output=True, text=True, check=True).stdout


try:
    header = readelf("-h")
    dynamic = readelf("-d")
    segments = readelf("-l")
    notes = readelf("-n")
    dynsyms = readelf("--dyn-syms")
except (OSError, subprocess.CalledProcessError) as e:
    print("FAIL readelf: %s" % e)
    sys.exit(1)

machine = re.search(r"Machine:\s+(.+)", header).group(1)
if not re.search(r"Type:\s+DYN", header) or "PIE" not in dynamic:
    fail("pie", "not a position-independent executable (type DYN with FLAGS_1 PIE)")
relro = re.search(r"^\s*GNU_RELRO", segments, re.M) is not None
now = "BIND_NOW" in dynamic or re.search(r"FLAGS_1.*\bNOW\b", dynamic) is not None
if not (relro and now):
    fail("relro", "full RELRO needs a GNU_RELRO segment and BIND_NOW (relro=%s, now=%s)" % (relro, now))
stack = re.search(r"^\s*GNU_STACK\s+(?:\S+\s+){4}(\w+)", segments, re.M)
if not stack or "E" in stack.group(1):
    fail("nx-stack", "the GNU_STACK segment is missing or executable")
if "__stack_chk_fail" not in dynsyms:
    fail("stack-protector", "the binary does not import __stack_chk_fail")
if not re.search(r"\b__\w+_chk\b", dynsyms):
    fail("fortify", "the binary imports no __*_chk function: _FORTIFY_SOURCE did not take effect")
if "aarch64" in machine.lower():
    if "BTI" not in notes or "PAC" not in notes:
        fail("branch", "no BTI and PAC in the GNU property note (aarch64)")
elif "x86-64" in machine.lower() or "advanced micro" in machine.lower():
    if "IBT" not in notes or "SHSTK" not in notes:
        fail("branch", "no IBT and SHSTK in the GNU property note (x86_64)")
else:
    fail("branch", "unknown machine %s" % machine)

try:
    with open(os.path.join(build, "compile_commands.json"), encoding="utf-8") as f:
        db = json.load(f)
except (OSError, ValueError) as e:
    db = None
    fail("flags", "compile_commands.json is unreadable: %s" % e)
if db is not None:
    units = [u for u in db if "/CMakeFiles/service" in u.get("command", "") or "src/" in u.get("file", "")]
    if not units:
        fail("flags", "compile_commands.json lists no unit translation unit")
    for u in units:
        cmd = u["command"]
        for flag in ("-fstack-clash-protection", "-D_FORTIFY_SOURCE=3", "-D_GLIBCXX_ASSERTIONS", "-fstack-protector-strong", "-fPIE",
                     "-ftrivial-auto-var-init=zero"):
            if flag not in cmd.split():
                fail("stack-clash" if flag == "-fstack-clash-protection" else "flags", "%s lacks %s" % (u["file"], flag))

print("\n".join(fails) if fails else "", end="\n" if fails else "")
print("hardening-check: %s" % ("ok" if not fails else "FAIL %d" % len(fails)))
sys.exit(1 if fails else 0)
