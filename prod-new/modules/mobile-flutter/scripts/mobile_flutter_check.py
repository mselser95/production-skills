#!/usr/bin/env python3
"""mobile-flutter module check: static, hermetic, no network, no flutter, no docker. `mobile_flutter_check.py [MODULE_DIR]` (default: this module)
or `mobile_flutter_check.py --emit-tokens` (prints lib/tokens/tokens.dart as the design system's token source resolves it).
Reads the module, and a few files of its siblings (the repository layout `prod-new/modules/<id>`): design-system (the token source and the Button's
variants and sizes), web-react (the API contract the Dart client mirrors, its recorded fixtures).
Prints `FAIL <rule>: <message>` per finding and a last line `mobile-flutter-check: <rules> rules, <n> findings`; exit 0 clean, 1 findings, 2 cannot run."""
import json
import os
import re
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import ds_tokens  # noqa: E402  (next to this file)

A = "apps/mobile-flutter"
MOD = MODULES = DS = WR = ""
findings = []
_reads = {}  # per run: each file is read from disk once
_files = None


def configure(mod):
    """Point every rule at one module directory (the selftest calls this once per case, in one process) and reset the findings."""
    global MOD, MODULES, DS, WR, findings, _reads, _files
    _reads = {}
    _files = None
    MOD = os.path.abspath(mod)
    MODULES = os.path.dirname(MOD)
    DS = os.path.join(MODULES, "design-system")
    WR = os.path.join(MODULES, "web-react")
    findings = []


def fail(rule, msg):
    findings.append("FAIL %s: %s" % (rule, msg))


def read(path):
    if path not in _reads:
        try:
            with open(path, encoding="utf-8") as f:
                _reads[path] = f.read()
        except (OSError, UnicodeDecodeError):
            _reads[path] = None
    return _reads[path]


def m(rel):
    return read(os.path.join(MOD, rel))


def all_files():
    global _files
    if _files is None:
        out = []
        for dp, dn, fn in os.walk(MOD):
            for f in fn:
                out.append(os.path.relpath(os.path.join(dp, f), MOD))
        _files = sorted(out)
    return _files


def dart_files(prefix):
    return [p for p in all_files() if p.startswith(A + "/" + prefix) and p.endswith(".dart")]


def strip_comments(text):
    text = re.sub(r"/\*[\s\S]*?\*/", "", text)
    return re.sub(r"(^|[^:'\"\\])//[^\n]*", r"\1", text)


RULE_NAMES = ("closed-world", "module-json", "manifest", "deny-list", "lockfile", "pins", "image-pin", "wrapper", "audit-gate", "telemetry", "analysis",
              "tokens", "palette", "raw-colour", "magic-number", "platform-manifests", "no-secret-define", "no-dynamic-code", "plain-storage", "layers",
              "contract", "button-parity", "config-changes", "tap-target", "theme-resolver", "obfuscation", "print", "http-boundary", "dart-io", "work-dir", "apt-snapshot", "image-cache", "fixtures-sync", "provenance", "no-skip", "guard", "flows", "budget", "ci-path", "no-schedule", "docs")


# ---- the closed world -------------------------------------------------------------------------------------------------------------------
def closed_world():
    want = (m("scripts/module-files.txt") or "").split()
    have = all_files()
    for extra in sorted(set(have) - set(want)):
        fail("closed-world", "file %s is not in scripts/module-files.txt (the module is a closed list)" % extra)
    for gone in sorted(set(want) - set(have)):
        fail("closed-world", "required file %s is missing" % gone)
    if sorted(want) != want:
        fail("closed-world", "scripts/module-files.txt is not sorted")
    for bad in have:
        if re.search(r"(^|/)(\.dart_tool|build|\.cache|coverage|\.idea|Pods|\.gradle)(/|$)|\.DS_Store$|\.flutter-plugins|\.packages$|\.iml$", bad):
            fail("closed-world", "build output, cache or generated platform junk in the module: %s" % bad)


def module_json():
    try:
        d = json.loads(m("module.json") or "")
    except ValueError:
        return fail("module-json", "module.json is not JSON")
    if d.get("id") != "mobile-flutter":
        fail("module-json", "id must be mobile-flutter")
    if d.get("requires") != ["monorepo-root"]:
        fail("module-json", "requires must be exactly monorepo-root (the design system is read by the module check, not at assembly)")
    if d.get("placement") != {".github/workflows/mobile-flutter.yml": "root", "apps/**": "root"}:
        fail("module-json", "placement must be exactly the workflow at the root and apps/** at the root")
    if d.get("units") != [{"id": "mobile-flutter", "kind": "app", "language": "dart", "path": "apps/mobile-flutter"}]:
        fail("module-json", "units must be exactly the one app unit mobile-flutter (kind app, language dart, path apps/mobile-flutter)")
    if set(d.get("exclude", [])) != {"README.md", "scripts/**"}:
        fail("module-json", "exclude must be README.md and scripts/**")
    if d.get("slots") != {}:
        fail("module-json", "the module has no slot")


# ---- the manifest, the lock file, the pins ---------------------------------------------------------------------------------------------
EXACT = re.compile(r"^\d+\.\d+\.\d+$")
DENY = re.compile(r"^(shared_preferences.*|hive.*|isar.*|sqflite.*|get_storage|path_provider.*|webview_.*|flutter_inappwebview.*|flutter_html|dio|chopper|retrofit|"
                  r"provider|riverpod.*|flutter_riverpod|flutter_bloc|bloc|get|getx|mobx|flutter_mobx|redux.*|go_router|auto_route|beamer|url_launcher.*|"
                  r"intl|firebase_.*|sentry.*|crashlytics.*|permission_handler|geolocator|camera|image_picker|device_info_plus|package_info_plus|"
                  r"flutter_secure_storage|local_auth|dart_eval|flutter_eval|js|ffi)$")


def pubspec():
    text = m(A + "/pubspec.yaml") or ""
    out = {"deps": {}, "dev": {}, "env": {}, "text": text}
    section = None
    for line in text.splitlines():
        if re.match(r"^\S", line):
            section = line.split(":")[0]
            continue
        mm = re.match(r"^  (\w+):\s*(.*)$", line)
        if mm and section in ("dependencies", "dev_dependencies", "environment"):
            key = {"dependencies": "deps", "dev_dependencies": "dev", "environment": "env"}[section]
            out[key][mm.group(1)] = mm.group(2).strip().strip("\"'")
    return out


def manifest():
    p = pubspec()
    text = p["text"]
    if not re.search(r"^name: mobile_flutter$", text, re.M):
        fail("manifest", "name must be mobile_flutter")
    if not re.search(r"^publish_to: none$", text, re.M):
        fail("manifest", "publish_to: none (the app is not a pub package)")
    if p["env"].get("sdk") != ">=3.14.0 <3.15.0" or p["env"].get("flutter") != ">=3.50.1 <3.51.0":
        fail("manifest", "environment must pin dart >=3.14.0 <3.15.0 and flutter >=3.50.1 <3.51.0 (the toolchain image's versions)")
    if set(p["deps"]) != {"flutter", "http"}:
        fail("manifest", "runtime dependencies are exactly flutter (the SDK) and http; any other package is a decision, not a default")
    if set(p["dev"]) != {"flutter_lints", "flutter_test", "integration_test"}:
        fail("manifest", "dev dependencies are exactly flutter_lints, flutter_test and integration_test")
    for n, v in {**p["deps"], **p["dev"]}.items():
        if n in ("flutter", "flutter_test", "integration_test"):
            continue  # SDK packages: `sdk: flutter` on the next line
        if not EXACT.match(v):
            fail("manifest", "%s: %r is not an exact version (no caret, no range, no path, no git)" % (n, v))
        if DENY.match(n):
            fail("deny-list", "dependency %s is on the deny list (a store, a web view, a state container, a router, a plugin with native code, an analytics or crash SDK is a decision, not a default)" % n)
    for n in p["deps"]:
        if DENY.match(n):
            fail("deny-list", "dependency %s is on the deny list" % n)
    for bad in re.findall(r"^\s+(git|path|url):", text, re.M):
        fail("manifest", "a %s dependency source is not allowed (hosted, pinned, locked only)" % bad)
    if "dependency_overrides" in text:
        fail("manifest", "dependency_overrides is not allowed")
    return p


def lockfile(p):
    lock = m(A + "/pubspec.lock")
    if lock is None:
        return fail("lockfile", "pubspec.lock is not committed (it is part of the unit: `make lock`)")
    pkgs = re.findall(r"^  (\S+):\n    dependency: \"?([^\"\n]+)\"?\n    description:\n(?:      .*\n)+?    source: (\w+)\n    version: \"([^\"]+)\"", lock, re.M)
    if not pkgs:
        return fail("lockfile", "pubspec.lock has no package entries in the expected layout")
    for name, dep, source, ver in pkgs:
        if source not in ("hosted", "sdk"):
            fail("lockfile", "%s comes from source %s: only hosted (pub.dev) and sdk packages are allowed" % (name, source))
    for blk in re.finditer(r"^  (\S+):\n    dependency: [^\n]*\n    description:\n((?:      .*\n)+)    source: hosted\n", lock, re.M):
        body = blk.group(2)
        if 'url: "https://pub.dev"' not in body:
            fail("lockfile", "%s is hosted somewhere other than https://pub.dev" % blk.group(1))
        if not re.search(r'sha256: "?[0-9a-f]{64}"?', body):
            fail("lockfile", "%s has no sha256 in the lock" % blk.group(1))
    by = {n: v for n, d, s, v in pkgs}
    for n, v in {**p["deps"], **p["dev"]}.items():
        if EXACT.match(v) and by.get(n) != v:
            fail("lockfile", "%s is %s in pubspec.yaml and %s in pubspec.lock" % (n, v, by.get(n)))
    if re.search(r"^  (shared_preferences|webview_flutter\w*|flutter_inappwebview\w*|hive|sqflite):", lock, re.M):
        fail("deny-list", "pubspec.lock holds a denied package (a transitive dependency counts)")
    sdk = re.search(r'^sdks:\n  dart: "([^"]+)"', lock, re.M)
    if not sdk or not sdk.group(1).startswith(">=3.14"):
        fail("lockfile", "pubspec.lock sdks.dart does not match the pinned Dart")
    return by


def image_lock():
    text = m(A + "/image.lock") or ""
    d = {}
    for line in text.splitlines():
        mm = re.match(r"^([A-Z_0-9]+)=(.*)$", line)
        if mm:
            d[mm.group(1)] = mm.group(2)
    return d


def image_pin():
    d = image_lock()
    for key in ("BASE_IMAGE", "OSV_IMAGE"):
        if not re.fullmatch(r"[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}", d.get(key, "")):
            fail("image-pin", "%s in image.lock is not pinned by sha256 digest: %r" % (key, d.get(key)))
    if not re.fullmatch(r"[0-9a-f]{64}", d.get("FLUTTER_ARCHIVE_SHA256", "")):
        fail("image-pin", "FLUTTER_ARCHIVE_SHA256 must be 64 hex digits")
    if not EXACT.match(d.get("FLUTTER_VERSION", "")) or not EXACT.match(d.get("DART_VERSION", "")):
        fail("image-pin", "FLUTTER_VERSION and DART_VERSION must be exact")
    dock = m(A + "/image/Dockerfile") or ""
    for needle in ("ARG BASE_IMAGE", "FROM ${BASE_IMAGE}", "ADD --checksum=sha256:${FLUTTER_ARCHIVE_SHA256} ", "dev.flutter.archive.sha256="):
        if needle not in dock:
            fail("image-pin", "image/Dockerfile lacks %r" % needle)
    if re.search(r"^FROM (?!\$\{BASE_IMAGE\}|scratch)", dock, re.M):
        fail("image-pin", "every FROM of image/Dockerfile must be the digest-pinned ${BASE_IMAGE}")
    if re.search(r"(?i)(?<!-)\b(android|jdk|cmdline-tools|sdkmanager|accept-licenses|licenses)\b", re.sub(r"(?m)^\s*#.*$", "", dock)):
        fail("image-pin", "the image must not install the Android SDK or accept licences (the owner's rule: stop and ask first)")
    for needle in ("flutter config --no-analytics", "dart --disable-analytics"):
        if needle not in (m(A + "/image/precache-verify.sh") or ""):
            fail("image-pin", "image/precache-verify.sh lacks %r (analytics off in the image)" % needle)
    p = pubspec()
    if d.get("FLUTTER_VERSION") and ">=%s " % d["FLUTTER_VERSION"] not in p["env"].get("flutter", "") + " ":
        fail("image-pin", "pubspec.yaml's flutter constraint does not start at image.lock's FLUTTER_VERSION")
    if d.get("DART_VERSION") and ">=%s " % d["DART_VERSION"] not in p["env"].get("sdk", "") + " ":
        fail("image-pin", "pubspec.yaml's sdk constraint does not start at image.lock's DART_VERSION")
    return d


def wrapper():
    for rel in (A + "/gates/in-flutter.sh", A + "/gates/audit.sh"):
        t = m(rel) or ""
        if not t:
            fail("wrapper", "%s is missing" % rel)
            continue
        code = "\n".join(l for l in t.splitlines() if not l.lstrip().startswith("#"))
        for needle, why in (("--cidfile", "a cidfile"), ("--cap-drop ALL", "all capabilities dropped"), ("no-new-privileges", "no-new-privileges"),
                            ("--pids-limit", "a pids limit"), ("--cpus", "a cpu limit"), ("--memory", "a memory limit"), ("--user", "a non-root user"),
                            ("mktemp -d", "the cidfile in a private mktemp directory"), ("=~ ^[0-9a-f]{64}$", "the 64-hex validation of the id")):
            if needle not in code:
                fail("wrapper", "%s: missing %s" % (rel, why))
        if "--privileged" in code or "docker.sock" in code or "--network host" in code or "--device" in code:
            fail("wrapper", "%s: --privileged, a docker socket, host networking or a device is forbidden" % rel)
        for ln in code.splitlines():
            if re.search(r"\bdocker\s+(rm|kill|stop)\b", ln) and not re.search(r'docker rm -f "\$id"', ln):
                fail("wrapper", "%s: container removal must be by the validated id only: %s" % (rel, ln.strip()[:80]))
        if "--network" not in code:
            fail("wrapper", "%s: the network is not set explicitly" % rel)
    w = m(A + "/gates/in-flutter.sh") or ""
    for needle in ('-v "$unit:/src:ro"', 'net="${IN_FLUTTER_NETWORK:-none}"', "--build-arg", "dev.flutter.archive.sha256"):
        if needle not in w:
            fail("wrapper", "gates/in-flutter.sh lacks %s (sources read-only, offline by default, the label check)" % needle)
    if re.search(r"--name\s+[\"']?[a-z]", w):
        fail("wrapper", "the container name must come from IN_FLUTTER_NAME, never a fixed name")
    for t in ("a", "b"):
        pass


def work_dir():
    w = m(A + "/gates/in-flutter.sh") or ""
    for needle in ('IN_FLUTTER_WORK must be a directory under', '"$unit"/.cache/*', "*/.git/*"):
        if needle not in w:
            fail("work-dir", "gates/in-flutter.sh lacks the IN_FLUTTER_WORK validation (%s)" % needle)


def apt_snapshot():
    d = image_lock()
    w = m(A + "/gates/in-flutter.sh") or ""
    if not re.fullmatch(r"\d{8}T\d{6}Z", d.get("DEBIAN_SNAPSHOT", "")):
        fail("apt-snapshot", "image.lock needs DEBIAN_SNAPSHOT (a snapshot.debian.org timestamp)")
    if not re.fullmatch(r"[0-9a-f]{64}", d.get("DEBIAN_INRELEASE_SHA256", "")):
        fail("apt-snapshot", "image.lock needs DEBIAN_INRELEASE_SHA256 (the sha256 of the snapshot's InRelease)")
    dock = m(A + "/image/Dockerfile") or ""
    code = "\n".join(l for l in dock.splitlines() if not l.lstrip().startswith("#"))
    if "http://" in code:
        fail("apt-snapshot", "image/Dockerfile has an http:// source: packages and archives come over https only")
    if code.count("https://snapshot.debian.org/archive/debian/%s/") != 2 or len(re.findall(r"^ARG DEBIAN_SNAPSHOT$", dock, re.M)) != 2:
        fail("apt-snapshot", "both stages of image/Dockerfile must read apt from the dated snapshot over https")
    if len(re.findall(r"^ARG DEBIAN_INRELEASE_SHA256$", dock, re.M)) != 2 or code.count('$DEBIAN_INRELEASE_SHA256  $(ls /var/lib/apt/lists/*_dists_trixie_InRelease)" | sha256sum -c -') != 4:
        fail("apt-snapshot", "both stages must check the InRelease hash after EACH apt-get update (twice per stage)")
    if code.count("Verify-Peer=false") != 4 or "Verify-Peer=false" in code.split("COPY --from=fetch")[-1]:
        fail("apt-snapshot", "TLS verification may be off only for the bootstrap update and install of ca-certificates (twice, once per stage), each followed by the InRelease check")
    if "Check-Valid-Until" in code and dock.count("safe HERE because the hash pin") != 2:
        fail("apt-snapshot", "Check-Valid-Until false must carry the comment saying why the hash pin makes it safe")
    for needle, why in (("DEBIAN_SNAPSHOT=$snapshot", "DEBIAN_SNAPSHOT"), ("DEBIAN_INRELEASE_SHA256=$inrelease", "DEBIAN_INRELEASE_SHA256"), ("PRECACHE_TREE_SHA256=$precache", "PRECACHE_TREE_SHA256")):
        if needle not in w:
            fail("apt-snapshot", "gates/in-flutter.sh must pass %s to the build" % why)
    if not re.fullmatch(r"[0-9a-f]{64}", d.get("PRECACHE_TREE_SHA256", "")):
        fail("apt-snapshot", "image.lock needs PRECACHE_TREE_SHA256 (the digest of everything `flutter precache` wrote)")
    if 'RUN --network=none /usr/local/bin/precache-verify.sh "$PRECACHE_TREE_SHA256"' not in dock or "COPY precache-verify.sh" not in dock or "flutter precache" in code:
        fail("apt-snapshot", "the Dockerfile must run image/precache-verify.sh (which runs `flutter precache` itself) and nothing else may precache")
    if not re.match(r"# syntax=docker/dockerfile:1@sha256:[0-9a-f]{64}\n", dock):
        fail("apt-snapshot", "the Dockerfile's first line must pin the BuildKit frontend by digest (`# syntax=docker/dockerfile:1@sha256:...`): `RUN --network=none` and `ADD --checksum` need it")
    pv = m(A + "/image/precache-verify.sh") or ""
    for needle in ("export LC_ALL=C", "find $roots -type l | while", "readlink", "lnk ", "comm -13", "comm -23", "the first-use commands wrote files outside the expected set:", "the first-use commands removed files that were there before:", "EXPECTED_REMOVED='^$'", "dart pub cache preload /opt/flutter/.pub-preload-cache/*.tar.gz", "get --offline --example", 'gone="$(grep -v -E "$EXPECTED_REMOVED" "$work/removed.paths" || true)"', 'comm -13 "$work/before" "$work/after" > "$work/delta"', '-newer "$work/marker"', "did not create", "-printf '%m %p", "find / -xdev \\( -path /proc", "-newer", 'roots="/opt/flutter $HOME"',
                   'find $roots -type f -print0 | sort -z > "$work/files0"',
                   'xargs -0 -r sha256sum < "$work/files0" | sed \'s/^\\([0-9a-f]*\\)  /\\1 /\' | sort -k2 > "$work/hashes"',
                   "find $roots -type f -printf '%m %p\\n' > \"$work/modes\""):
        if needle not in pv:
            fail("apt-snapshot", "image/precache-verify.sh lacks %r (delta of bin/cache, modes, symlinks as text, vanished files, expected set)" % needle)
    # NO exclusion: the three lines that build the digest input are exact (above), and no line may filter anything out beyond the enumerated ones.
    allowed_filters = (
        '''unexpected="$( { cat "$work/delta.paths"; printf '%s\\n' "$stray"; } | grep -v '^$' | sort -u | grep -v -E "$EXPECTED" || true)"''',
        'gone="$(grep -v -E "$EXPECTED_REMOVED" "$work/removed.paths" || true)"',
        'find / -xdev \\( -path /proc -o -path /sys -o -path /dev -o -path "$work" \\) -prune -o',
    )
    excl = re.compile(r"grep\s+(-\S+\s+)*-\S*v|-not\s+-path|!\s+-path|-prune|\bsed\b[^|]*['\"]\s*/[^'\"]*/\s*d\b|\bsed\b[^|]*['\"]\s*\d+\s*d\b")
    for ln in pv.splitlines():
        code_ln = re.sub(r" #.*$", "", ln).strip()
        if code_ln.startswith("#") or not excl.search(code_ln):
            continue
        if not any(code_ln.startswith(a) for a in allowed_filters):
            fail("apt-snapshot", "image/precache-verify.sh filters something out of the digest (no exclusion is allowed beyond the enumerated ones): %s" % code_ln[:90])
    for tok, n in (('"$work/files0"', 2), ('"$work/hashes"', 2), ('"$work/modes"', 2)):
        if pv.count(tok) != n:
            fail("apt-snapshot", "image/precache-verify.sh uses %s %d times, expected %d (the digest input is built by the three exact lines and read once)" % (tok, pv.count(tok), n))
    pvcode = "\n".join(re.sub(r" #.*$", "", l) for l in pv.splitlines() if not l.lstrip().startswith("#"))
    if "mtime" in pvcode or "%T" in pvcode or "%Y" in pvcode or "%t" in pvcode:
        fail("apt-snapshot", "the precache digest must not contain a timestamp")


def audit_gate():
    t = m(A + "/gates/audit.sh") or ""
    for needle in ("--control)", "GHSA-9v85-q87q-g4vg", "OSV_IMAGE", "scan source --lockfile"):
        if needle not in t:
            fail("audit-gate", "gates/audit.sh lacks %r" % needle)
    if not re.search(r"archive[\s\S]*version: \"3\.3\.7\"", m(A + "/gates/audit-control/pubspec.lock") or ""):
        fail("audit-gate", "gates/audit-control/pubspec.lock must hold archive 3.3.7 (the red control)")
    if "rc\" in 0)" not in t.replace("$rc", "rc") and 'case "$rc" in 0)' not in t:
        fail("audit-gate", "audit.sh must treat 'could not reach the database' as a failure, not as clean")


def telemetry():
    w = m(A + "/gates/in-flutter.sh") or ""
    for v in ("FLUTTER_SUPPRESS_ANALYTICS=true", "DART_SUPPRESS_ANALYTICS=true", "CI=true"):
        if v not in w:
            fail("telemetry", "gates/in-flutter.sh does not set %s (nothing may phone home in a gate)" % v)


def analysis():
    t = m(A + "/analysis_options.yaml") or ""
    for needle in ("include: package:flutter_lints/flutter.yaml", "strict-casts: true", "strict-inference: true", "strict-raw-types: true",
                   "avoid_print: error", "unawaited_futures", "avoid_dynamic_calls", "use_build_context_synchronously", "require_trailing_commas"):
        if needle not in t:
            fail("analysis", "analysis_options.yaml lacks %r" % needle)
    if re.search(r":\s*(ignore|info|warning)\s*$", re.sub(r"^\s*todo: ignore\s*$", "", t, flags=re.M), re.M):
        fail("analysis", "analysis_options.yaml lowers a rule to ignore/info/warning (only `todo` may be ignored)")
    ex = re.search(r"^  exclude:\n((?:    - .*\n)+)", t, re.M)
    if ("exclude:" in t) and (not ex or sorted(re.findall(r"- (\S+)", ex.group(1))) != ["android/**", "build/**", "ios/**"]):
        fail("analysis", "analysis_options.yaml may exclude exactly build/**, android/** and ios/** (no Dart lives there) and nothing else")
    s = m(A + "/gates/steps.sh") or ""
    if "flutter analyze --fatal-infos --fatal-warnings" not in s:
        fail("analysis", "gates/steps.sh must run `flutter analyze --fatal-infos --fatal-warnings`")
    if "--set-exit-if-changed" not in s:
        fail("analysis", "gates/steps.sh must run `dart format --set-exit-if-changed`")
    for p in all_files():
        if p.endswith(".dart") and re.search(r"//\s*ignore(_for_file)?\s*:", m(p) or "") and p not in (A + "/lib/tokens/tokens.dart", A + "/test/guard_test.dart", A + "/test/support/rules.dart"):
            fail("analysis", "%s: an analyzer suppression comment" % p)


# ---- design tokens ---------------------------------------------------------------------------------------------------------------------
TOKEN_LINE = re.compile(r"^  static const (Color|double|FontWeight|Duration) (\w+) = (.+);$")


def tokens():
    text = m(A + "/lib/tokens/tokens.dart")
    if text is None:
        return fail("tokens", "lib/tokens/tokens.dart is missing")
    try:
        want = ds_tokens.tokens(os.path.join(DS, "packages", "tokens"))
    except (OSError, ValueError, KeyError) as e:
        return fail("tokens", "the design system's token source cannot be resolved (%s)" % type(e).__name__)
    have = []
    cls = None
    src = None
    for ln in text.splitlines():
        sm = re.match(r"^  // (\S+)$", ln)
        if sm:
            src = sm.group(1)
            continue
        c = re.match(r"^abstract final class (Ds\w+) \{$", ln)
        if c:
            cls = c.group(1)
            continue
        t = TOKEN_LINE.match(ln)
        if t:
            have.append((cls, t.group(1), t.group(2), t.group(3), src))
            src = None
        elif ln.startswith("  static"):
            fail("tokens", "a token line that does not follow the generated layout: %s" % ln.strip()[:80])
    wmap = {(c, n): (t, e, p) for c, t, n, e, p in want}
    hmap = {(c, n): (t, e, p) for c, t, n, e, p in have}
    for k in sorted(set(wmap) - set(hmap)):
        fail("tokens", "%s.%s is in the design system (%s) and missing here" % (k[0], k[1], wmap[k][2]))
    for k in sorted(set(hmap) - set(wmap)):
        fail("tokens", "%s.%s (%s) is not a design-system token" % (k[0], k[1], hmap[k][2]))
    for k in sorted(set(wmap) & set(hmap)):
        if wmap[k] != hmap[k]:
            fail("tokens", "%s.%s drifted: the design system says %s = %s, the file has %s = %s" % (k[0], k[1], wmap[k][2], wmap[k][1], hmap[k][2], hmap[k][1]))
    if "GENERATED" not in text.split("\n", 1)[0]:
        fail("tokens", "tokens.dart must start with the GENERATED header")


def palette():
    text = m(A + "/lib/ui/palette.dart") or ""
    toks = m(A + "/lib/tokens/tokens.dart") or ""
    for cls, mode in (("DsLightColors", "light"), ("DsDarkColors", "dark")):
        names = re.findall(r"static const Color (\w+) =", re.search(r"abstract final class %s \{(.*?)\n\}" % cls, toks, re.S).group(1)) if re.search(r"abstract final class %s \{" % cls, toks) else []
        assigned = re.findall(r"^\s+(\w+): %s\.(\w+),$" % cls, text, re.M)
        if not names or sorted(n for n, _ in assigned) != sorted(names) or any(a != b for a, b in assigned):
            fail("palette", "Palette.%s must assign every %s colour to the field of the same name" % (mode, cls))
        fields = re.findall(r"^  final Color (\w+);$", text, re.M)
        if sorted(fields) != sorted(names):
            fail("palette", "the Palette fields are not exactly the %s colours" % cls)


def ui_source():
    out = {}
    for p in all_files():
        if p.startswith(A + "/lib/") and p.endswith(".dart"):
            out[p] = m(p) or ""
    return out


DESIGN_LINE_RULES = (
    ("raw-colour", re.compile(r"\bColor\s*\(|\bColor\.(from\w*|new)\b|\bColors\.|\bCupertinoColors\.|\b(HSLColor|HSVColor|ColorSwatch|MaterialColor)\b"), "a Color constructed or torn off outside lib/tokens/tokens.dart (only the tokens file constructs a colour)", None),
    ("magic-number", re.compile(r"\b(fontSize|width|height|dimension|horizontal|vertical|minWidth|minHeight|strokeWidth)\s*[:=]\s*-?\d|\b(EdgeInsets\.(all|only)|BorderRadius\.circular|Radius\.circular|SizedBox\.square|Size\.square|Size)\s*\(\s*-?\d"), "a number where a design token exists", "/lib/ui/platform_metrics.dart"),
    ("no-dynamic-code", re.compile(r"dart:mirrors|dart:ffi|DynamicLibrary|Isolate\.spawnUri|loadLibrary\s*\("), "dynamic code (mirrors, ffi, spawnUri, deferred loading)", None),
    ("plain-storage", re.compile(r"shared_preferences|SharedPreferences|\bhive\b|sqflite|get_storage|webview|dart:html", re.I), "a plain on-device store or a web view in the app source", None),
    ("no-secret-define", re.compile(r"""fromEnvironment\(\s*['"][^'"]*(KEY|SECRET|TOKEN|PASSWORD|PRIVATE|CREDENTIAL)""", re.I), "a define whose name says it is a secret (a define is compiled into the app)", None),
    ("platform-manifests", re.compile(r"""['"]http://|\bUri\.http\s*\(|scheme\s*:\s*['"]http['"]|\$(\{[^}]*\}|\w+)://""", re.I), "a plain http:// address in the app source", None),
    ("print", re.compile(r"\b(print|debugPrint|debugPrintStack|dumpErrorToConsole)\b|\bdeveloper\.log\b|\b(stdout|stderr)\b|dart:developer"), "printing outside lib/log.dart (stdout, stderr, print): logs carry an event name only", "/lib/log.dart"),
    ("no-secret-define", re.compile(r"\bdefaultValue\s*:"), "a baked default on a define: configuration comes from the allowlisted --dart-define names only", None),
    ("http-boundary", re.compile(r"package:http/|\bHttpClient\b"), "the HTTP client is built in lib/wiring.dart and used only in lib/data/api_client.dart", ("/lib/wiring.dart", "/lib/data/api_client.dart")),
    ("dart-io", re.compile(r"""['"]dart:io['"]"""), "dart:io outside lib/data and lib/wiring.dart", ("/lib/wiring.dart", "/lib/data/")),
    ("obfuscation", re.compile(r"\bString\.fromCharCodes?\s*\(|\bbase64(Url)?Decode\b|\bbase64(Url)?\.decode\b|\bBase64Decoder\b"), "a string rebuilt from character codes or base64", None),
)


def design_rules():
    for p, t in ui_source().items():
        if p == A + "/lib/tokens/tokens.dart":
            continue
        code = re.sub(r"""(['"])\s+(['"])""", "", strip_comments(t))  # adjacent string literals are one string: 'http' '://x' is 'http://x'
        for rule, rx, why, exempt in DESIGN_LINE_RULES:
            allowed = (exempt,) if isinstance(exempt, str) else (exempt or ())
            if any(p == A + e or (e.endswith("/") and p.startswith(A + e)) for e in allowed):
                continue
            if not rx.search(code):  # one pass over the file first: the lines are only located on a hit
                continue
            for i, ln in enumerate(code.splitlines(), 1):
                if rx.search(ln):
                    fail(rule, "%s:%d: %s" % (p, i, why))
    reads = [p for p, t in ui_source().items() if re.search(r"\b(String|bool|int)\.fromEnvironment\(", t) and p != A + "/lib/main.dart"]
    for p in reads:
        fail("no-secret-define", "%s reads a define: only lib/main.dart may" % p)
    cfg = m(A + "/lib/shared/config.dart") or ""
    main = m(A + "/lib/main.dart") or ""
    names = re.findall(r"""fromEnvironment\(\s*'([^']+)'""", main)
    if names != ["API_BASE_URL"] or "allowedDefineNames = <String>['API_BASE_URL']" not in cfg:
        fail("no-secret-define", "main.dart must read exactly API_BASE_URL and config.dart's allowlist must name only it")


def platform_manifests():
    man = m(A + "/android/app/src/main/AndroidManifest.xml") or ""
    if not re.search(r'android:usesCleartextTraffic\s*=\s*"false"', man):
        fail("platform-manifests", 'AndroidManifest.xml must set android:usesCleartextTraffic="false"')
    if re.search(r'usesCleartextTraffic\s*=\s*"true"|networkSecurityConfig', man):
        fail("platform-manifests", "AndroidManifest.xml allows cleartext traffic")
    if not re.search(r'android:allowBackup\s*=\s*"false"', man):
        fail("platform-manifests", 'AndroidManifest.xml must set android:allowBackup="false"')
    perms = re.findall(r'uses-permission[^>]*android:name\s*=\s*"([^"]+)"', man)
    if perms != ["android.permission.INTERNET"]:
        fail("platform-manifests", "the only permission is android.permission.INTERNET, found %s" % perms)
    for need in ("orientation|keyboardHidden|keyboard|screenSize|smallestScreenSize|locale|layoutDirection|fontScale|screenLayout|density|uiMode",):
        if 'android:configChanges="%s"' % need not in man:
            fail("config-changes", "the activity must carry Flutter's own android:configChanges (%s): without it Android restarts the activity and drops all app state on rotation, font-scale and dark-mode changes" % need)
    if 'android:theme="@android:style/Theme.Light.NoTitleBar"' not in man:
        fail("config-changes", "the activity must set android:theme (a platform no-title-bar theme): without it the default theme draws an action bar with the app label above the Flutter UI")
    for attr in ('android:launchMode="singleTop"', 'android:taskAffinity=""', 'android:hardwareAccelerated="true"', 'android:windowSoftInputMode="adjustResize"', 'android:name="flutterEmbedding"'):
        if attr not in man:
            fail("config-changes", "AndroidManifest.xml lacks the stock activity attribute %s" % attr)
    dbg = m(A + "/android/app/src/debug/AndroidManifest.xml") or ""
    nsc = m(A + "/android/app/src/debug/res/xml/network_security_config_debug.xml") or ""
    if 'android:networkSecurityConfig="@xml/network_security_config_debug"' not in dbg:
        fail("platform-manifests", "the debug overlay manifest must point at @xml/network_security_config_debug")
    doms = re.findall(r"<domain[^>]*>([^<]+)</domain>", nsc)
    if doms != ["10.0.2.2"] or "<base-config" in nsc or nsc.count('cleartextTrafficPermitted="true"') != 1:
        fail("platform-manifests", "the debug network security config allows cleartext for exactly 10.0.2.2 and nothing else, with no base config")
    for pth in all_files():
        if pth.startswith(A + "/android/") and "/src/debug/" not in pth and pth.endswith(".xml") and ("cleartextTrafficPermitted" in (m(pth) or "") or "networkSecurityConfig" in (m(pth) or "")):
            fail("platform-manifests", "%s: cleartext or a network security config outside the debug source set (a release build has none)" % pth)
    plist = m(A + "/ios/Runner/Info.plist") or ""
    if not plist:
        fail("platform-manifests", "ios/Runner/Info.plist is missing")
    if re.search(r"NSAppTransportSecurity|NSAllowsArbitraryLoads|NSExceptionAllowsInsecureHTTPLoads|NSAllowsLocalNetworking", plist.replace("<!--", "\x00").split("\x00")[0] + re.sub(r"<!--.*?-->", "", plist, flags=re.S)):
        fail("platform-manifests", "Info.plist relaxes App Transport Security (the default, https only, must stand)")
    mk = m(A + "/Makefile") or ""
    rel = [l for l in mk.splitlines() if l.lstrip().startswith("flutter build apk")]
    if len(rel) != 1 or "--obfuscate" not in rel[0] or "--split-debug-info" not in rel[0]:
        fail("platform-manifests", "the release-apk target must build with --obfuscate and --split-debug-info")
    if "build/symbols" in mk and "gitignore" and "build/" not in (m(A + "/.gitignore") or ""):
        fail("platform-manifests", ".gitignore must keep build/ (the split debug info) out of the repository")


def layers():
    allowed = {"tokens": set(), "format": {"data"}, "data": set(), "ui": {"tokens"}, "shared": {"ui", "data", "tokens", "format"},
               "features": {"ui", "data", "shared", "tokens", "format"}}
    for p, t in ui_source().items():
        rel = p[len(A + "/lib/"):]
        parts = rel.split("/")
        if len(parts) == 1:
            continue
        here = parts[0]
        feat = parts[1] if here == "features" and len(parts) > 2 else None
        uris = [q for d in re.findall(r"^\s*(?:import|export)\s+[^;]*;", strip_comments(t), re.M) for q in re.findall(r"""['"]([^'"]+)['"]""", d)]
        for imp in uris:
            if imp.startswith("package:mobile_flutter/"):
                tgt = imp[len("package:mobile_flutter/"):]
            elif imp.startswith(("package:", "dart:")):
                continue
            else:
                segs = parts[:-1]
                for s in imp.split("/"):
                    if s == "..":
                        segs = segs[:-1]
                    elif s != ".":
                        segs.append(s)
                tgt = "/".join(segs)
            tp = tgt.split("/")
            if len(tp) == 1:
                fail("layers", "%s imports the app root (%s)" % (p, imp))
            elif tp[0] == here:
                if here == "features" and tp[1] != feat:
                    fail("layers", "%s: feature %s imports feature %s" % (p, feat, tp[1]))
            elif tp[0] not in allowed.get(here, set()):
                fail("layers", "%s: %s imports %s" % (p, here, tp[0]))


# ---- the contract with the web client, the Button, the fixtures --------------------------------------------------------------------------
def kebab_to_camel(s):
    parts = s.split("-")
    return parts[0] + "".join(x[:1].upper() + x[1:] for x in parts[1:])


def ts_union(text, name):
    mm = re.search(r"export type %s = ([^;]+);" % name, text)
    return [kebab_to_camel(x) for x in re.findall(r"'([a-z-]+)'", mm.group(1))] if mm else None


def dart_enum(text, name):
    mm = re.search(r"enum %s \{([^}]*)\}" % name, text)
    return [x.strip() for x in mm.group(1).replace("\n", " ").split(",") if x.strip()] if mm else None


def contract():
    ts = read(os.path.join(WR, "packages", "api-client", "src", "errors.ts"))
    acc = read(os.path.join(WR, "packages", "api-client", "src", "schemas", "account.ts"))
    cfg = read(os.path.join(WR, "apps", "web", "src", "config.ts"))
    dart = m(A + "/lib/data/api_error.dart") or ""
    if ts is None or acc is None or cfg is None:
        return fail("contract", "web-react's api-client sources are not readable (the Dart client mirrors them)")
    for tsn, dn in (("IssueCode", "IssueCode"), ("NetworkReason", "NetworkReason"), ("BodyReason", "BodyReason"), ("RequestReason", "RequestReason")):
        if ts_union(ts, tsn) != dart_enum(dart, dn):
            fail("contract", "%s differs from the shared api-client: %s vs %s" % (dn, ts_union(ts, tsn), dart_enum(dart, dn)))
    views = re.search(r"readonly view: ([^;]+);", ts)
    want_views = [kebab_to_camel(x) for x in re.findall(r"'([a-z-]+)'", views.group(1))] if views else None
    if want_views != dart_enum(dart, "ErrorViewKind"):
        fail("contract", "ErrorViewKind differs from the shared api-client's ErrorView.view")
    for needle in ("status == 401", "status == 403", "status == 404", "status == 408 || status == 429 || status >= 500"):
        if needle not in dart:
            fail("contract", "describeError lost the rule `%s` of the shared api-client" % needle)
    pat = re.search(r"DECIMAL_PATTERN = /(.+)/;", acc)
    cur = re.search(r"CURRENCY_PATTERN = /(.+)/;", acc)
    mx = re.search(r"MAX_DECIMAL_LENGTH = (\d+);", acc)
    dacc = m(A + "/lib/data/account.dart") or ""
    if not pat or ("r'%s'" % pat.group(1)) not in dacc:
        fail("contract", "the decimal pattern of data/account.dart differs from the shared api-client's")
    if not cur or ("r'%s'" % cur.group(1)) not in dacc:
        fail("contract", "the currency pattern of data/account.dart differs from the shared api-client's")
    if not mx or "const int maxDecimalLength = %s;" % mx.group(1) not in dacc:
        fail("contract", "maxDecimalLength differs from the shared api-client's MAX_DECIMAL_LENGTH")
    for key in ("'id'", "'displayName'", "'balance'", "'updatedAt'", "'amount'", "'currency'"):
        if key not in dacc:
            fail("contract", "data/account.dart no longer validates the key %s" % key)
    tmo = re.search(r"REQUEST_TIMEOUT_MS = (\d+);", cfg)
    cli = m(A + "/lib/data/api_client.dart") or ""
    if not tmo or "Duration(seconds: %d)" % (int(tmo.group(1)) // 1000) not in cli:
        fail("contract", "the default request timeout differs from the web app's REQUEST_TIMEOUT_MS")
    for needle in ("AbortableRequest", "abortTrigger: abortTrigger", "Future.any", "maxBodyBytes", "_jsonType"):
        if needle not in cli:
            fail("contract", "data/api_client.dart lost %s (timeouts, cancellation, bounded body, content type)" % needle)


def button_parity():
    ds = read(os.path.join(DS, "packages", "ui", "src", "components", "Button", "Button.tsx")) or ""
    v = re.search(r"BUTTON_VARIANTS = \[([^\]]+)\]", ds)
    s = re.search(r"BUTTON_SIZES = \[([^\]]+)\]", ds)
    btn = m(A + "/lib/ui/button.dart") or ""
    want_v = re.findall(r"'(\w+)'", v.group(1)) if v else None
    want_s = re.findall(r"'(\w+)'", s.group(1)) if s else None
    if want_v != dart_enum(btn, "ButtonVariant"):
        fail("button-parity", "ButtonVariant differs from the design system's BUTTON_VARIANTS %s" % want_v)
    if want_s != dart_enum(btn, "ButtonSize"):
        fail("button-parity", "ButtonSize differs from the design system's BUTTON_SIZES %s" % want_s)
    if not re.search(r"enabled: _active,", btn) or "hint: widget.loading ? busyHint : null" not in btn:
        fail("button-parity", "while loading the Button must report disabled and the busy hint whatever the caller passes (semantics enabled: _active, hint: busyHint)")
    if "onTap: _active ? _activate : null" not in btn or "void _activate()" not in btn:
        fail("button-parity", "a loading Button must not call onPressed")
    if "ExcludeSemantics" not in btn:
        fail("button-parity", "icons must be hidden from assistive technology (ExcludeSemantics)")


def fixtures_sync():
    for name in ("account-get.200", "account-get.404", "account-get.502"):
        mine = m(A + "/test/fixtures/%s.json" % name)
        theirs = read(os.path.join(WR, "packages", "api-client", "fixtures", name + ".json"))
        try:
            if json.loads(mine or "") != json.loads(theirs or ""):
                fail("fixtures-sync", "test/fixtures/%s.json differs from web-react's recorded fixture" % name)
        except ValueError:
            fail("fixtures-sync", "test/fixtures/%s.json or web-react's copy is missing or not JSON" % name)


# ---- tests discipline, guard, flows ---------------------------------------------------------------------------------------------------------
SKIPPED = re.compile(r"\bskip\s*:|@Skip\b|\bsolo\s*:|markTestSkipped|\bskip\s*\(")


def tests():
    ts = [p for p in all_files() if p.startswith((A + "/test/", A + "/integration_test/")) and p.endswith(".dart") and "/support/" not in p]
    if not ts:
        fail("no-skip", "the unit has no test file")
    for p in ts:
        t = m(p) or ""
        first = t.split("\n", 1)[0]
        if not first.startswith("// provenance: "):
            fail("provenance", "%s: line 1 must be a provenance header" % p)
        elif not re.search(r"ttl: \d{4}-\d{2}-\d{2};", first) or "subject: " not in first:
            fail("provenance", "%s: the provenance header needs a ttl date and a subject" % p)
        if p.endswith("guard_test.dart"):
            continue
        code = strip_comments(t)
        if SKIPPED.search(code):  # one pass over the file; the lines are only located when there is a hit
            for i, ln in enumerate(code.splitlines(), 1):
                if SKIPPED.search(ln):
                    fail("no-skip", "%s:%d: a skipped or soloed test" % (p, i))
    s = m(A + "/gates/steps.sh") or ""
    if "flutter test --machine | dart tool/test_report.dart" not in s or "pipefail" not in s:
        fail("no-skip", "the test step must pipe `flutter test --machine` into tool/test_report.dart under pipefail (zero tests and a skip are red)")
    r = m(A + "/tool/test_report.dart") or ""
    for needle in ("passed > 0", "skipped == 0", "failed == 0", "--self-check"):
        if needle not in r:
            fail("no-skip", "tool/test_report.dart lost %r" % needle)
    for needle in ("test_report.dart --self-check", "bundle_check.dart --self-check"):
        if needle not in s:
            fail("no-skip", "gates/steps.sh selftest-tools must run `%s` (the red controls of the tools)" % needle)


def guard():
    rules = m(A + "/test/support/rules.dart") or ""
    gt = m(A + "/test/guard_test.dart") or ""
    names = re.findall(r"^  '([a-z-]+)': \(Files f\)", rules, re.M)
    fx = re.findall(r"^  '([a-z-]+)': \(", gt.split("final Map<String, ({Files bad, Files good})> _fixtures", 1)[-1].split("final List<", 1)[0], re.M)
    if not names:
        fail("guard", "test/support/rules.dart declares no rule")
    for n in names:
        if n not in fx:
            fail("guard", "rule %s has no bad/good fixture in test/guard_test.dart" % n)
    for n in fx:
        if n not in names:
            fail("guard", "fixture %s names no rule" % n)
    for needle in ("cleartext in a profile source set", "a release network security config", "a permission added in the release manifest", "adjacent string literals", "a Color.fromARGB tear-off", "HSLColor to a colour", "an interpolation into ://", "a debugPrint tear-off", "HttpClient.new", "dart:io without a prefix"):
        if needle not in gt:
            fail("guard", "test/guard_test.dart lost the bypass fixture %r" % needle)
    need = {"raw-colour", "dart-io", "magic-number", "no-dynamic-code", "no-webview", "plain-storage", "print", "log-argument", "error-in-text", "define-names", "secret-name",
            "hardcoded-secret", "cleartext", "http-boundary", "platform-channel", "permissions", "import-boundary", "no-skip", "suppression"}
    for n in sorted(need - set(names)):
        fail("guard", "the guard must keep the rule %s" % n)
    for needle in ("the bad fixture is refused", "the good fixture passes", "the real source obeys every rule", "ui imports data", "a feature imports the app root"):
        if needle not in gt:
            fail("guard", "test/guard_test.dart lost %r" % needle)


def flows():
    y = m(A + "/acceptance/flows.yaml") or ""
    ids = re.findall(r"^  - id: (F\d+)$", y, re.M)
    if not ids:
        return fail("flows", "acceptance/flows.yaml has no flow")
    tagged = set()
    for p in all_files():
        if p.startswith((A + "/test/", A + "/integration_test/")) and p.endswith(".dart"):
            tagged |= set(re.findall(r"^\s*// @flow:(F\d+)\s*$", m(p) or "", re.M))
    for i in ids:
        if i not in tagged:
            fail("flows", "flow %s has no test tagged `// @flow:%s`" % (i, i))
    for t in sorted(tagged - set(ids)):
        fail("flows", "a test is tagged @flow:%s, which acceptance/flows.yaml does not list" % t)
    web = read(os.path.join(WR, "apps", "web", "e2e", "flows.yaml"))
    if web is not None and re.findall(r"^  - id: (F\d+)$", web, re.M) != ids:
        fail("flows", "the flow ids differ from the web app's e2e/flows.yaml (the clients stay comparable)")
    integ = m(A + "/integration_test/account_flow_test.dart") or ""
    if "IntegrationTestWidgetsFlutterBinding" not in integ:
        fail("flows", "the opt-in integration lane lost its binding")


# ---- budget, CI path, schedule, docs ----------------------------------------------------------------------------------------------------------
def budget():
    try:
        b = json.loads(m(A + "/budget.json") or "")
    except ValueError:
        return fail("budget", "budget.json is not JSON")
    if set(b) != {"mainJsGzip", "engineGzip", "restGzip"} or not all(isinstance(v, int) and v > 0 for v in b.values()):
        fail("budget", "budget.json must hold positive integers for exactly mainJsGzip, engineGzip, restGzip")
    s = m(A + "/gates/steps.sh") or ""
    if "dart tool/bundle_check.dart build/web budget.json" not in s:
        fail("budget", "the build step must end with the budget and secret check (tool/bundle_check.dart build/web budget.json)")
    bc = m(A + "/tool/bundle_check.dart") or ""
    for needle in ("final List<RegExp> secretPatterns", "over its budget", "--self-check"):
        if needle not in bc:
            fail("budget", "tool/bundle_check.dart lost %r" % needle)


def ci_path():
    wf = m(".github/workflows/mobile-flutter.yml") or ""
    mk = m(A + "/Makefile") or ""
    for needle in ("make image", "make deps", "make check-fast", "make build", "make audit"):
        if needle not in wf:
            fail("ci-path", "the workflow does not run `%s`" % needle)
    if len(re.findall(r"^  [a-z][\w-]*:\n    runs-on:", wf, re.M)) != 1:
        fail("ci-path", "the workflow must be ONE job (the ~2 GB toolchain image exists once per run, and the guard test runs once)")
    key = r"hashFiles\('apps/mobile-flutter/image\.lock', 'apps/mobile-flutter/image/Dockerfile'\)"
    if not re.search(r"uses: actions/cache/restore@[0-9a-f]{40}[^\n]*\n\s+with:\n\s+path: [^\n]*mobile-flutter-sdk\.tar\n\s+key: [^\n]*" + key + r"[^\n]*run_id[^\n]*\n\s+restore-keys: \|\n\s+mobile-flutter-sdk-\$\{\{ " + key, wf):
        fail("image-cache", "the workflow must RESTORE the image tar with actions/cache/restore pinned by SHA: a key carrying the run id and restore-keys on the hashFiles(image.lock, image/Dockerfile) prefix (the newest entry wins)")
    if not re.search(r"if: steps\.image\.outputs\.built == 'true'\n\s+uses: actions/cache/save@[0-9a-f]{40}[^\n]*\n\s+with:\n\s+path: [^\n]*mobile-flutter-sdk\.tar\n\s+key: [^\n]*run_id", wf):
        fail("image-cache", "a rebuilt image must be SAVED under a key of its own (actions/cache/save pinned by SHA, only when built=true), so a bad entry does not stay the newest")
    if re.search(r"^\s+actions: write", wf, re.M):
        fail("image-cache", "the workflow must not ask for actions: write (document the manual `gh cache delete` instead)")
    for needle in ('docker load -i "$IMAGE_TAR"', 'rm -f "$IMAGE_TAR"', "docker save", "gates/in-flutter.sh --print-tag", "make image", "gh cache delete"):
        if needle not in wf:
            fail("image-cache", "the workflow lacks `%s` (restore on a hit, rebuild and save on a miss or a bad tar, the manual step documented)" % needle)
    for tgt in ("image", "deps", "format", "analyze", "test", "guard", "selftest-tools", "build", "audit", "check-fast", "verify", "lock", "release-apk"):
        if not re.search(r"^%s:" % re.escape(tgt), mk, re.M):
            fail("ci-path", "the Makefile has no target %s" % tgt)
    if not re.search(r"^check-fast: format analyze test selftest-tools$", mk, re.M):
        fail("ci-path", "check-fast must be format, analyze, test and the tools' red controls")
    if "timeout 110" not in mk:
        fail("ci-path", "the gates run under `timeout 110` (nothing over two minutes)")
    if not re.search(r"^verify: check-fast build audit$", mk, re.M):
        fail("ci-path", "verify must be check-fast, build, audit")


def no_schedule():
    for p in all_files():
        if p.endswith((".yml", ".yaml")) and (re.search(r"^\s*schedule:", m(p) or "", re.M) or re.search(r"^\s*-?\s*cron:", m(p) or "", re.M)):
            fail("no-schedule", "%s declares a schedule (the unit's CI never runs on a clock)" % p)
    wf = m(".github/workflows/mobile-flutter.yml") or ""
    if not re.search(r"^permissions:\n  contents: read$", wf, re.M):
        fail("no-schedule", "the workflow must declare read-only permissions (contents: read)")
    if re.search(r"^\s+(contents|id-token|pull-requests|packages|actions): write", wf, re.M):
        fail("no-schedule", "the workflow grants a write permission")
    for u in re.findall(r"uses: (\S+)", wf):
        if not re.fullmatch(r"[\w./-]+@[0-9a-f]{40}", u):
            fail("no-schedule", "action %s is not pinned by a full commit SHA" % u)
    if "secrets." in wf:
        fail("no-schedule", "the workflow references a secret")


def docs():
    r = m("README.md") or ""
    for needle in ("## Decisions", "## Not proven", "### Parity table", "## What was built", "## Pins", "## Registration", "| Aspect | Design-system `Button` (React / CSS) | Dart `Button`"):
        if needle not in r:
            fail("docs", "README.md lacks %r" % needle)
    d = image_lock()
    for v in (d.get("FLUTTER_VERSION"), d.get("DART_VERSION")):
        if v and v not in r:
            fail("docs", "README.md does not mention the pinned version %s" % v)
    for url in ("https://docs.flutter.dev", "https://dart.dev", "https://storage.googleapis.com/flutter_infra_release/releases/releases_linux.json", "https://google.github.io/osv-scanner"):
        if url not in r:
            fail("docs", "README.md cites no source at %s" % url)
    block = re.search(r"```pins\n(.*?)\n```", r, re.S)
    p = pubspec()
    want = sorted(["%s %s" % (n, v) for n, v in {**p["deps"], **p["dev"]}.items() if EXACT.match(v)] +
                  ["flutter %s" % d.get("FLUTTER_VERSION"), "dart %s" % d.get("DART_VERSION")])
    if not block or block.group(1).split("\n") != want:
        fail("pins", "the README pins block must list exactly: %s" % ", ".join(want))
    for needle in ("## Check on a device", "trusted by its key and label only", "(14500000; web only, on disk:", "analytics opt-out relies on the environment", "out of the rules' reach", "monorepo-root-ci-selftest.sh"):
        if needle.lower() not in r.lower():
            fail("docs", "README.md must say %r" % needle)
    for needle in ("no device or emulator run", "no iOS build", "no store packaging", "no screen-reader run"):
        if needle not in r:
            fail("docs", "the Not proven section must say %r" % needle)


def run(mod):
    """Runs every rule over the module at `mod`; returns the findings (None when there is no module.json)."""
    configure(mod)
    if not os.path.isfile(os.path.join(MOD, "module.json")):
        return None
    closed_world()
    module_json()
    p = manifest()
    lockfile(p)
    image_pin()
    wrapper()
    audit_gate()
    telemetry()
    analysis()
    tokens()
    palette()
    design_rules()
    platform_manifests()
    layers()
    contract()
    button_parity()
    fixtures_sync()
    tests()
    guard()
    flows()
    budget()
    ci_path()
    no_schedule()
    docs()
    work_dir()
    apt_snapshot()
    tap_target()
    theme_resolver()
    return findings


def tap_target():
    pm = m(A + "/lib/ui/platform_metrics.dart") or ""
    btn = m(A + "/lib/ui/button.dart") or ""
    if "const double minTapTarget = 48.0;" not in pm or len(re.findall(r"^const ", strip_comments(pm), re.M)) != 1:
        fail("tap-target", "lib/ui/platform_metrics.dart must hold exactly one constant: const double minTapTarget = 48.0;")
    if "minHeight: minTapTarget" not in btn or "minWidth: minTapTarget" not in btn:
        fail("tap-target", "the Button's touch area must be at least minTapTarget in both directions")
    bt = m(A + "/test/button_test.dart") or ""
    if "meetsGuideline(androidTapTargetGuideline)" not in bt or "meetsGuideline(iOSTapTargetGuideline)" not in bt:
        fail("tap-target", "test/button_test.dart must assert the Android and iOS tap target guidelines")


def theme_resolver():
    for p, t in ui_source().items():
        if p in (A + "/lib/tokens/tokens.dart", A + "/lib/ui/palette.dart"):
            continue
        for i, ln in enumerate(strip_comments(t).splitlines(), 1):
            if re.search(r"\bDs(Light|Dark)Colors\b", ln):
                fail("theme-resolver", "%s:%d: the light or dark colour class read outside the palette resolver (lib/ui/palette.dart)" % (p, i))
    for rel in ("/lib/boundary.dart", "/lib/app.dart"):
        if "Palette.for" not in (m(A + rel) or ""):
            fail("theme-resolver", "%s must take its colours from Palette.forContext / Palette.forBrightness" % rel)


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "--emit-tokens":
        sys.stdout.write(ds_tokens.emit(os.path.join(os.path.dirname(os.path.dirname(HERE)), "design-system", "packages", "tokens")))
        sys.exit(0)
    mod = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..")
    res = run(mod)
    if res is None:
        print("mobile-flutter-check: %s has no module.json" % os.path.abspath(mod), file=sys.stderr)
        sys.exit(2)
    for f in res:
        print(f)
    print("mobile-flutter-check: %d rules, %d findings" % (len(RULE_NAMES), len(res)))
    sys.exit(1 if res else 0)


if __name__ == "__main__":
    main()
