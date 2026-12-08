#!/usr/bin/env bash
# service-rust-check.sh [--only RULE] [unit-dir]: hermetic static check of the Rust service unit (bash + python3, no cargo, no docker, no network,
# seconds). Default dir: the unit this script sits in (gates/ and scripts/ are both one level below it). Prints `FAIL <rule>: <why>` per violation
# and `service-rust-check: ok|FAIL n`. Every rule PARSES its input (image.lock keys, the Dockerfile's instructions, the Makefile's targets, the
# workflow's keys, deny.toml as TOML, the Rust sources with comments blanked); a rule that crashes reports `FAIL <rule>: internal error` (never a
# traceback, never a silent pass), and `self-count` fails when a rule did not reach its end. The check executes NOTHING of the unit it judges.
# This file is shipped twice, byte-identical: gates/unit-check.sh (the unit's copy, run by `make rules`) and scripts/service-rust-check.sh (the
# module's copy, which the module selftest drives); the `copy` rule judges that in the module tree.
#
# WHAT THIS CHECK CANNOT CATCH (state, do not assume):
#   - that an image digest still resolves, that the Dockerfile builds, or that a gate command does what its name says: the gates themselves
#     (make gates) judge that; this check proves the wiring around them exists and is intact
#   - the zone purity of the sources: tests/architecture.rs compiles them for a target with no std and is the judge; this check only proves it runs
#   - a PR that edits this script and the files it pins together: CODEOWNERS + branch protection on gates/, the workflow and image.lock
#   - the recovery behaviour itself: the tests are; this check reads the source for the shape of each promise and that its tests exist
#
# RULES
#   files            every required file exists
#   readable         a symlink, a special file or a file that is not UTF-8 FAILS (never skipped)
#   secrets          no private key material in the tree
#   gitignore        target/ and .cache/ are ignored
#   image-lock       image.lock: BASE_IMAGE is name:tag@sha256:<64 hex> of the Rust image of RUST_VERSION, never latest; cargo-deny version and the
#                    archive hashes; the tag carries both versions; no other key; observability/image.lock is digest-pinned too
#   toolchain        rust-toolchain.toml channel == RUST_VERSION == image tag; clippy, rustfmt and the bare-metal target listed AND added by the Dockerfile
#   dockerfile       one FROM, the lock's base by build arg; cargo-deny by ADD --checksum; labels; no package manager, curl or wget; no root user
#   wrapper-shape    gates/in-rust.sh: read-only unit, tmpfs target, network none by default, non-root, no capability, bounded, cidfile in a private
#                    mktemp -d with the canonical TMPDIR guard, the id validated, removal by id only, the client a background job with stdin, run_fg and
#                    on_signal (143 after TERM, 130 after INT, a second signal exits at once), the exit code preserved
#   container-starts  nothing but gates/in-rust.sh starts a container (docker/podman/nerdctl run or create, also `compose run`), nothing removes a
#                    docker object but `docker rm -f "$id"`; no recipe, workflow step or other gate starts one
#   gates-wired      the Makefile's `gates` target runs rules, fmt --check, clippy -D warnings, build, tests, audit, in that order, each through the
#                    wrapper (or its gate script); fetch is the only recipe with network besides the audit; no recipe line cannot fail
#   tests-judged     run-tests.sh: the summary lines are the verdict (a floor, no failed, no ignored, every binary reported)
#   audit-gate       audit.sh: cargo-deny over the locked tree, network, fatal on any finding or failed fetch, the verdict line required; deny.toml:
#                    yanked/unmaintained/unsound denied, no ignore, crates.io only, no git source, licenses deny by default
#   workflow-shape   rust-unit.yml: every action pinned by a 40-hex SHA, contents: read only, no schedule, no secrets, no pull_request_target, the
#                    paths filters list the files the gates read, the steps run make image, fetch and gates
#   recovery-rules   recovery runs once (claimed atomically before the journal is read), rebuilds everything or nothing, a malformed / refused /
#                    repeated / unknown-kind entry fails it naming index and id and never an amount, nothing is served before it, readiness is the
#                    POSITIVE recovered state, the process recovers before it listens; and the tests that prove each exist
#   placement        (module tree only) module.json places the gate files, puts the workflow at the repository root, and keeps scripts/ out of a unit
#   copy             (module tree only) scripts/service-rust-check.sh and gates/unit-check.sh are byte-identical
#   self-count       every rule above reached its end
set -uo pipefail
only=""
case "${1:-}" in
  --only) only="${2:-}"; [ -n "$only" ] || { echo "usage: service-rust-check.sh [--only RULE] [unit-dir]" >&2; exit 2; }; shift 2 ;;
esac
[ "$#" -le 1 ] || { echo "usage: service-rust-check.sh [--only RULE] [unit-dir]" >&2; exit 2; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
unit="${1:-$here}"
[ -d "$unit" ] || { echo "service-rust-check: $unit is not a directory" >&2; exit 2; }
exec python3 -I -B - "$unit" "$only" <<'PYCHECK'
import os, re, stat, sys, tomllib

D, ONLY = os.path.abspath(sys.argv[1]), sys.argv[2]
RULES = ["files", "readable", "secrets", "gitignore", "image-lock", "toolchain", "dockerfile", "wrapper-shape", "container-starts",
         "gates-wired", "tests-judged", "audit-gate", "workflow-shape", "recovery-rules", "placement", "copy", "self-count"]
if ONLY and ONLY not in RULES:
    print("service-rust-check: unknown rule %r" % ONLY, file=sys.stderr); sys.exit(2)
FAILS, RAN, END = [], set(), set()
CURRENT = [""]

def fail(rule, why):
    FAILS.append((rule, why)); print("FAIL %s: %s" % (rule, why))

def raw(rel):
    try:
        with open(os.path.join(D, rel), encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return None

def need(rule, rel):
    t = raw(rel)
    if t is None:
        fail(rule, "%s is missing or not readable UTF-8" % rel)
    return t

def nocomment(t):
    return "\n".join(l for l in t.splitlines() if not l.lstrip().startswith("#"))

def logical(t):
    out, cur, n0 = [], "", 0
    for n, l in enumerate(t.splitlines(), 1):
        if not cur:
            n0 = n
        if l.endswith("\\"):
            cur += l[:-1] + " "; continue
        out.append((n0, cur + l)); cur = ""
    if cur:
        out.append((n0, cur))
    return out

def strip_rs(src, keep_strings=False):
    """Rust source with comments and string/char literal contents blanked (newlines kept), so a rule never matches prose."""
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if src.startswith("//", i):
            j = src.find("\n", i); j = n if j < 0 else j
            out.append(" " * (j - i)); i = j
        elif src.startswith("/*", i):
            depth, j = 1, i + 2
            while j < n and depth:
                if src.startswith("/*", j): depth += 1; j += 2
                elif src.startswith("*/", j): depth -= 1; j += 2
                else: j += 1
            out.append("".join(ch if ch == "\n" else " " for ch in src[i:j])); i = j
        elif c == '"' and keep_strings:
            out.append(c); i += 1
        elif c == '"':
            j = i + 1
            while j < n and src[j] != '"':
                j += 2 if src[j] == "\\" else 1
            out.append('"' + "".join(ch if ch == "\n" else " " for ch in src[i + 1:j]) + '"'); i = j + 1
        else:
            out.append(c); i += 1
    return "".join(out)

def fn_body(code, name):
    """The text of `fn name(...) {...}` (balanced braces), or None."""
    m = re.search(r"\bfn\s+%s\b[^{;]*\{" % re.escape(name), code)
    if not m:
        return None
    depth, j = 1, m.end()
    while j < len(code) and depth:
        depth += {"{": 1, "}": -1}.get(code[j], 0); j += 1
    return code[m.start():j]

def rule(name):
    def deco(fn):
        if ONLY and ONLY != name and name != "self-count":
            return fn
        RAN.add(name); CURRENT[0] = name
        try:
            fn()
            END.add(name)
        except Exception as ex:  # a crashing rule is a FAIL, never a pass
            fail(name, "internal error (%s: %s)" % (type(ex).__name__, str(ex)[:120]))
        return fn
    return deco

SKIP_DIRS = {".git", "target", ".cache"}
def tree_files():
    for root, dirs, files in os.walk(D):
        dirs[:] = sorted(x for x in dirs if x not in SKIP_DIRS)
        for f in sorted(files):
            yield os.path.join(root, f)

def lock_pairs(rel, rule_name):
    t = need(rule_name, rel)
    pairs = {}
    for n, l in enumerate((t or "").splitlines(), 1):
        if not l.strip() or l.lstrip().startswith("#"):
            continue
        m = re.fullmatch(r"([A-Za-z0-9_.]+)\s*=\s*(\S.*?)", l)
        if not m:
            fail(rule_name, "%s:%d is not KEY=value or a comment: %r" % (rel, n, l[:60])); continue
        if m.group(1) in pairs:
            fail(rule_name, "%s:%d repeats %s" % (rel, n, m.group(1)))
        pairs[m.group(1)] = m.group(2)
    return pairs

# ---- files ----------------------------------------------------------------------------------------------------------------------------
REQUIRED = ["Cargo.toml", "Cargo.lock", "rust-toolchain.toml", "rustfmt.toml", "clippy.toml", "deny.toml", "Makefile", "image.lock", "image/Dockerfile",
            "gates/in-rust.sh", "gates/audit.sh", "gates/run-tests.sh", "gates/unit-check.sh", ".github/workflows/rust-unit.yml", ".gitignore", "README.md",
            "production.yaml", "src/main.rs", "crates/domain/Cargo.toml", "crates/app/Cargo.toml", "crates/adapter/Cargo.toml", "crates/platform/Cargo.toml",
            "crates/domain/src/recovery.rs", "crates/app/src/ledger.rs", "crates/platform/src/boot.rs", "crates/adapter/src/http.rs", "tests/architecture.rs",
            "observability/RUNBOOK.md", "observability/image.lock"]
@rule("files")
def _():
    for rel in REQUIRED:
        if not os.path.isfile(os.path.join(D, rel)):
            fail("files", "%s is missing" % rel)

# ---- readable -------------------------------------------------------------------------------------------------------------------------
@rule("readable")
def _():
    for p in tree_files():
        rel = os.path.relpath(p, D)
        st = os.lstat(p)
        if stat.S_ISLNK(st.st_mode):
            fail("readable", "%s is a symlink" % rel); continue
        if not stat.S_ISREG(st.st_mode):
            fail("readable", "%s is a special file" % rel); continue
        try:
            with open(p, "rb") as f:
                f.read().decode("utf-8")
        except UnicodeDecodeError:
            fail("readable", "%s is not UTF-8" % rel)

# ---- secrets --------------------------------------------------------------------------------------------------------------------------
_KEY = re.compile("-----BEGIN" + r" [A-Z ]*PRIV" + "ATE KEY-----")
@rule("secrets")
def _():
    for p in tree_files():
        try:
            with open(p, encoding="utf-8") as f:
                if _KEY.search(f.read()):
                    fail("secrets", "%s holds private key material" % os.path.relpath(p, D))
        except (OSError, UnicodeDecodeError):
            pass

# ---- gitignore ------------------------------------------------------------------------------------------------------------------------
@rule("gitignore")
def _():
    t = need("gitignore", ".gitignore") or ""
    pats = [l.strip() for l in t.splitlines() if l.strip() and not l.startswith("#")]
    for need_ in ("target/", ".cache/"):
        if need_ not in pats:
            fail("gitignore", ".gitignore does not ignore %s" % need_)
    for p in pats:
        if p in ("*", "/*", "src", "src/", "crates", "crates/", "gates", "gates/", "tests", "tests/", "image", "image/", "Cargo.lock", "image.lock", "deny.toml"):
            fail("gitignore", "the pattern %r hides a file of the unit" % p)

# ---- image-lock -----------------------------------------------------------------------------------------------------------------------
LOCK_KEYS = {"BASE_IMAGE", "RUST_VERSION", "IMAGE_TAG", "CARGO_DENY_VERSION", "CARGO_DENY_SHA256_X86_64", "CARGO_DENY_SHA256_AARCH64"}
LOCK = {}
@rule("image-lock")
def _():
    L = lock_pairs("image.lock", "image-lock")
    LOCK.update(L)
    for k in sorted(set(L) - LOCK_KEYS):
        fail("image-lock", "image.lock has an unknown key %s" % k)
    for k in sorted(LOCK_KEYS - set(L)):
        fail("image-lock", "image.lock lacks %s" % k)
    b = L.get("BASE_IMAGE", "")
    m = re.fullmatch(r"rust:(\d+\.\d+\.\d+)(?:-[a-z0-9]+)*@sha256:[0-9a-f]{64}", b)
    if not m:
        fail("image-lock", "BASE_IMAGE must be rust:X.Y.Z[-variant]@sha256:<64 hex> (a tag without a digest, or latest, is refused): %r" % b[:80])
    elif m.group(1) != L.get("RUST_VERSION"):
        fail("image-lock", "BASE_IMAGE's tag version %s is not RUST_VERSION %s" % (m.group(1), L.get("RUST_VERSION")))
    if "slim" in b:
        fail("image-lock", "BASE_IMAGE is a slim variant: the tests signal the service with `kill`, which only the full image ships")
    for k in ("RUST_VERSION", "CARGO_DENY_VERSION"):
        if not re.fullmatch(r"\d+\.\d+\.\d+", L.get(k, "")):
            fail("image-lock", "%s must be X.Y.Z" % k)
    for k in ("CARGO_DENY_SHA256_X86_64", "CARGO_DENY_SHA256_AARCH64"):
        if not re.fullmatch(r"[0-9a-f]{64}", L.get(k, "")):
            fail("image-lock", "%s must be 64 lowercase hex digits" % k)
    if L.get("CARGO_DENY_SHA256_X86_64") and L.get("CARGO_DENY_SHA256_X86_64") == L.get("CARGO_DENY_SHA256_AARCH64"):
        fail("image-lock", "the two cargo-deny archive hashes are equal: one architecture would verify the other's file")
    tag = L.get("IMAGE_TAG", "")
    if not re.fullmatch(r"[a-z0-9][a-z0-9._-]*:[A-Za-z0-9._-]+", tag) or tag.endswith(":latest"):
        fail("image-lock", "IMAGE_TAG must be name:tag and not latest: %r" % tag)
    elif L.get("RUST_VERSION", "?") not in tag or L.get("CARGO_DENY_VERSION", "?") not in tag:
        fail("image-lock", "IMAGE_TAG %r must carry RUST_VERSION and CARGO_DENY_VERSION (a version bump must move the tag)" % tag)
    o = lock_pairs("observability/image.lock", "image-lock")
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", o.get("prometheus.digest", "")) or o.get("prometheus.tag", "latest") == "latest":
        fail("image-lock", "observability/image.lock: the promtool image must be a tag (not latest) with an index digest")

# ---- toolchain ------------------------------------------------------------------------------------------------------------------------
@rule("toolchain")
def _():
    tc = tomllib.loads(need("toolchain", "rust-toolchain.toml") or "")["toolchain"]
    v = LOCK.get("RUST_VERSION") or lock_pairs("image.lock", "toolchain").get("RUST_VERSION")
    if tc.get("channel") != v:
        fail("toolchain", "rust-toolchain.toml channel %r is not RUST_VERSION %r of image.lock" % (tc.get("channel"), v))
    for comp in ("clippy", "rustfmt"):
        if comp not in tc.get("components", []):
            fail("toolchain", "rust-toolchain.toml does not list the component %s" % comp)
    if "thumbv7em-none-eabi" not in tc.get("targets", []):
        fail("toolchain", "rust-toolchain.toml does not list the bare-metal target the zone-purity test compiles for")
    df = nocomment(need("toolchain", "image/Dockerfile") or "")
    for tok in ("rustup component add clippy rustfmt", "rustup target add thumbv7em-none-eabi", '"$(rustc --version | cut -d\' \' -f2)" = "${RUST_VERSION}"'):
        if tok not in df:
            fail("toolchain", "image/Dockerfile does not run `%s`: the image would lack what rust-toolchain.toml lists (rustup would install at gate time)" % tok)
    rv = re.search(r'^rust-version\s*=\s*"(\d+\.\d+)', raw("Cargo.toml") or "", re.M)
    if not rv or not (v or "").startswith(rv.group(1) + "."):
        fail("toolchain", "Cargo.toml rust-version %r is not the major.minor of RUST_VERSION %r" % (rv.group(1) if rv else None, v))

# ---- dockerfile -----------------------------------------------------------------------------------------------------------------------
@rule("dockerfile")
def _():
    t = need("dockerfile", "image/Dockerfile") or ""
    ins = [(n, l) for n, l in logical(nocomment(t)) if l.strip()]
    froms = [l for _, l in ins if re.match(r"\s*FROM\b", l, re.I)]
    if froms != ["FROM ${BASE_IMAGE}"]:
        fail("dockerfile", "the only FROM must be `FROM ${BASE_IMAGE}` (the digest comes from image.lock); got %r" % froms)
    if not any(re.fullmatch(r"ARG BASE_IMAGE", l.strip()) for _, l in ins):
        fail("dockerfile", "`ARG BASE_IMAGE` (no default) is missing")
    for _, l in ins:
        m = re.fullmatch(r"\s*ARG\s+(BASE_IMAGE|CARGO_DENY_SHA256|CARGO_DENY_VERSION|RUST_VERSION)=.*", l)
        if m:
            fail("dockerfile", "ARG %s has a default: the value must come only from image.lock" % m.group(1))
    adds = [l for _, l in ins if re.match(r"\s*(ADD|COPY)\b", l, re.I)]
    if len(adds) != 1 or not re.fullmatch(r"ADD --checksum=sha256:\$\{CARGO_DENY_SHA256\} https://github\.com/EmbarkStudios/cargo-deny/releases/download/\$\{CARGO_DENY_VERSION\}/cargo-deny-\$\{CARGO_DENY_VERSION\}-\$\{CARGO_DENY_ARCH\}-unknown-linux-musl\.tar\.gz /tmp/cargo-deny\.tar\.gz", adds[0].strip() if adds else ""):
        fail("dockerfile", "cargo-deny must come from ONE `ADD --checksum=sha256:${CARGO_DENY_SHA256} <the release archive on github.com/EmbarkStudios/cargo-deny>` (the build verifies the hash before unpacking); got %r" % adds)
    low = "\n".join(l for _, l in ins)
    for rx, what in ((r"\b(curl|wget)\b", "curl or wget"), (r"\bapt(-get)?\b", "a package manager (nothing unpinned is installed)"), (r"\bUSER\s+root\b", "USER root"),
                     (r":latest\b", "a latest tag"), (r"\|\s*(ba)?sh\b", "a pipe into a shell"), (r"\bcargo\s+install\b", "cargo install (it compiles unpinned crates at build time)")):
        if re.search(rx, low):
            fail("dockerfile", "image/Dockerfile uses %s" % what)
    for lab in ("io.prod.service-rust.base-image", "io.prod.service-rust.cargo-deny-sha256", "io.prod.service-rust.dockerfile-sha256"):
        if lab not in low:
            fail("dockerfile", "the label %s is missing: the wrapper refuses an image whose labels are not the lock's" % lab)

# ---- wrapper-shape --------------------------------------------------------------------------------------------------------------------
@rule("wrapper-shape")
def _():
    w = nocomment(need("wrapper-shape", "gates/in-rust.sh") or "")
    wj = re.sub(r"\\\n[ \t]*", " ", w)
    toks = [
        ('net="${RUST_NETWORK:-none}"', "the network defaults to none"),
        ('case "$net" in bridge|none) ;;', "RUST_NETWORK is validated (bridge or none)"),
        ('--network "$net"', "the container's network is the validated value"),
        ('-v "$unit:/work:ro"', "the unit is mounted read-only"),
        ('--tmpfs "/work/target:rw,exec,nosuid,size=3g,', "target/ is a tmpfs (nothing a test builds survives, and flock works)"),
        ("--read-only", "the root filesystem is read-only"),
        ("--cap-drop ALL", "every capability is dropped"),
        ("--security-opt no-new-privileges", "no new privileges"),
        ('--user "$(id -u):$(id -g)"', "the container runs as the caller, non-root"),
        ("--cpus 2", "a cpu limit"), ("--memory 4g", "a memory limit"), ("--pids-limit 1024", "a pids limit"),
        ('--cidfile "$cidd/cid"', "the container id goes to a cidfile"),
        ('cidd="$(mktemp -d "${TMPDIR:-/tmp}/in-rust-cid.XXXXXX")"', "the cidfile directory is a private mktemp -d"),
        ('case "$(cd "$cidd" && pwd -P)/" in "$(cd "$unit" && pwd -P)"/*)', "the canonical TMPDIR guard: the cidfile directory is not under the mounted unit"),
        ("[[ $id =~ ^[0-9a-f]{64}$ ]]", "the container id is validated as 64 lowercase hex digits"),
        ('docker rm -f "$id" >/dev/null 2>&1', "the container is removed by id"),
        ("trap cleanup EXIT", "the container is removed on every exit"),
        ('"$@" <&0 &', "the docker client runs as a background job with the caller's stdin"),
        ('wait "$child" || r=$?', "the wrapper waits for the client and keeps its exit code"),
        ("trap 'on_signal 143' TERM", "TERM exits 143"), ("trap 'on_signal 130' INT", "INT exits 130"),
        ('trap "exit $1" TERM INT', "a second signal exits at once with the first signal's code"),
        ('kill -s TERM "$child"', "the signal is forwarded to the client"),
        ('run_fg "${cmd[@]}" || rc=$?', "the container runs through run_fg"),
        ("RUSTUP_AUTO_INSTALL=0", "rustup cannot install anything at gate time"),
        ('-e CARGO_NET_OFFLINE=true -e CARGO_HOME=/tmp/cargo-home', "an offline run tells cargo it is offline and keeps CARGO_HOME on the tmpfs"),
        ('sha256sum <"$unit/image/Dockerfile"', "the Dockerfile hash is sha256"), ('shasum -a 256 <"$unit/image/Dockerfile"', "the Dockerfile hash has the shasum fallback"),
    ]
    for tok, why in toks:
        if tok not in w:
            fail("wrapper-shape", "gates/in-rust.sh lost: %s (`%s` missing)" % (why, tok[:60]))
    if re.search(r"--(privileged|cap-add|pid\s*=?\s*host|network\s*=?\s*host|ipc\s*=?\s*host|device)\b|--net(?:work)?[ =]+host\b", wj):
        fail("wrapper-shape", "gates/in-rust.sh grants a privilege (privileged, cap-add, host namespace, device)")
    if re.search(r"--name\b|--rm=false|docker\s+run\b[^\n]*\s-d\b|--detach", wj):
        fail("wrapper-shape", "gates/in-rust.sh names or detaches a container: removal is by cidfile id only, and nothing may outlive the wrapper")
    for m in re.finditer(r'(?:-v|--mount)[ =]+"?(\$\{?\w+\}?[^ "]*)', wj):
        src = m.group(1).split(":")[0]
        if "cidd" in src:
            fail("wrapper-shape", "the cidfile directory is mounted into the container")
    if not w.rstrip().endswith('rc=0\nrun_fg "${cmd[@]}" || rc=$?\nexit "$rc"'):
        fail("wrapper-shape", "gates/in-rust.sh must end by running the container through run_fg and exiting with its code (the exit code is preserved)")
    if re.search(r"\bcksum\b", w):
        fail("wrapper-shape", "gates/in-rust.sh uses cksum (a CRC32) to bind the image to its Dockerfile: use sha256")
    mc = re.search(r'if \[ "\$net" = none \]; then\n(.*?)\nelse\n(.*?)\nfi\n', w, re.S)
    if not mc:
        fail("wrapper-shape", "gates/in-rust.sh does not choose the cache mount by network (offline: read-only; bridge: writable)")
    else:
        off, on = mc.group(1), mc.group(2)
        if 'cache_mount=(-v "$unit/.cache/cargo/registry:/tmp/cargo-home/registry:ro")' not in off or "/work/.cache" in off:
            fail("wrapper-shape", "an offline gate must mount only the registry, READ-ONLY, under a tmpfs CARGO_HOME (a gate that runs unit code must not be able to rewrite the sources the next gate compiles)")
        if 'cache_mount=(-v "$unit/.cache:/work/.cache")' not in on or "CARGO_HOME=/work/.cache/cargo" not in on:
            fail("wrapper-shape", "the networked gates (fetch, audit) must be the ones with the writable cache")
    if len(re.findall(r'-v "\$unit/\.cache', w)) != 2 or '"${cache_mount[@]}"' not in w:
        fail("wrapper-shape", "the cache is mounted somewhere other than the two cache_mount lines")
    if not re.search(r'case "\$\(uname -m\)" in', w):
        fail("wrapper-shape", "the architecture of cargo-deny's pinned hash is not chosen from uname -m")

# ---- container-starts -----------------------------------------------------------------------------------------------------------------
_DK = r"""(?:\bdocker(?:-compose)?|\bpodman|\bnerdctl|"?\$\{?DOCKER\w*\}?"?|\$\(DOCKER\w*\))"""
_DRUN = _DK + r"\s+(?:(?:container|compose)\s+)?(?:run|create)\b"
_DBUILD = _DK + r"\s+(?:buildx?\s+)?(?:build|commit|import|load|pull)\b"
_DDEL = _DK + r"\s+(?:container\s+|image\s+|volume\s+|network\s+|system\s+)?(rm|rmi|kill|stop|prune|pause)\b[^\n]*"
@rule("container-starts")
def _():
    files = ["Makefile", ".github/workflows/rust-unit.yml"] + sorted(os.path.join("gates", n) for n in (os.listdir(os.path.join(D, "gates")) if os.path.isdir(os.path.join(D, "gates")) else []) if n.endswith(".sh") and n != "unit-check.sh")
    for rel in files:
        t = raw(rel)
        if t is None:
            continue
        for n, l in logical(nocomment(t)):
            if re.search(_DRUN, l):
                if rel != "gates/in-rust.sh":
                    fail("container-starts", "%s:%d starts a container (`docker run/create`, also `compose run`): only gates/in-rust.sh may, it alone removes its container by id" % (rel, n))
                elif "compose" in l or "--cidfile" not in l:
                    fail("container-starts", "%s:%d starts a container without --cidfile (or through compose, which cannot record the id)" % (rel, n))
        joined = re.sub(r"\\\n[ \t]*", " ", nocomment(t))
        if rel != "gates/in-rust.sh" and re.search(_DBUILD, joined):
            fail("container-starts", "%s builds or pulls an image: only `gates/in-rust.sh --build-image` does" % rel)
        for m in re.finditer(_DDEL, joined):
            if rel != "gates/in-rust.sh" or re.split(r"&&|;|\|\|", m.group(0))[0].strip() != 'docker rm -f "$id" >/dev/null 2>&1':
                fail("container-starts", "%s: `%s` removes a docker object other than the id read from the wrapper's own cidfile" % (rel, m.group(0)[:50]))
    mk = raw("Makefile") or ""
    for n, l in logical(mk):
        if not l.lstrip().startswith("#") and re.search(r"\b(docker|podman|nerdctl)\b", l) and "gates/in-rust.sh" not in l:
            fail("container-starts", "Makefile:%d names a container runtime: recipes go through gates/in-rust.sh" % n)

# ---- gates-wired ----------------------------------------------------------------------------------------------------------------------
def make_targets(text):
    """{target: (prereqs, [recipe lines])} for the plain `name: prereqs` rules of the Makefile."""
    tg, cur = {}, None
    for n, l in logical(text):
        if l.startswith("\t"):
            if cur is not None:
                tg[cur][1].append(l.strip())
            continue
        m = re.match(r"([A-Za-z0-9_.-]+)\s*:(?!=)\s*(.*)$", l)
        if m and not l.startswith("#") and not m.group(1).startswith("."):
            cur = m.group(1); tg[cur] = (m.group(2).split(), [])
        else:
            cur = None
    return tg
@rule("gates-wired")
def _():
    mk = need("gates-wired", "Makefile") or ""
    tg = make_targets(mk)
    if "IN_RUST := gates/in-rust.sh" not in mk:
        fail("gates-wired", "`IN_RUST := gates/in-rust.sh` is not defined")
    want = {"image": "$(IN_RUST) --build-image", "fetch": "RUST_NETWORK=bridge $(IN_RUST) cargo fetch --locked", "rules": "bash gates/unit-check.sh",
            "gate-fmt": "$(IN_RUST) cargo fmt --all --check", "gate-build": "$(IN_RUST) cargo build --workspace --locked",
            "gate-test": "gates/run-tests.sh", "audit": "gates/audit.sh"}
    for t, line in want.items():
        if t not in tg or tg[t][1] != [line]:
            fail("gates-wired", "Makefile target %s must be exactly `%s` (got %r)" % (t, line, tg.get(t, (0, "absent"))[1]))
    c = tg.get("gate-clippy", (0, []))[1]
    if len(c) != 1 or not all(x in c[0] for x in ("$(IN_RUST) cargo clippy", "--workspace", "--locked", "--all-targets", "-D warnings")) or c[0].count("-D warnings") != 1 or c[0].strip().endswith("-A warnings"):
        fail("gates-wired", "gate-clippy must run `$(IN_RUST) cargo clippy --workspace --locked --all-targets -- -D warnings`; got %r" % c)
    if re.search(r"-A\s|--allow|-W\s|--warn|--cap-lints", c[0] if c else ""):
        fail("gates-wired", "gate-clippy lowers a lint level")
    g = tg.get("gates")
    if not g or g[0] != ["rules", "gate-fmt", "gate-clippy", "gate-build", "gate-test", "audit"]:
        fail("gates-wired", "`gates` must depend on rules gate-fmt gate-clippy gate-build gate-test audit, in that order (got %r)" % (g[0] if g else None))
    if g and g[1] != ['@echo "gates: ok"']:
        fail("gates-wired", "`gates` must end with its own ok line")
    if len(re.findall(r"^\.PHONY:.*\bgates\b", mk, re.M)) != 1:
        fail("gates-wired", "`gates` is not declared .PHONY (a file named gates would turn it off)")
    for t, (pre, rec) in tg.items():
        for l in rec:
            if re.match(r"-|@-", l) or re.search(r"\|\|\s*(true|:)\b|;\s*true\b|\|\|\s*exit\s+0", l):
                fail("gates-wired", "Makefile target %s has a recipe line that cannot fail: %r" % (t, l[:70]))
            if t in want or t in ("gate-clippy", "gates"):
                if re.search(r"(^|[ ;&|])cargo\b", l) and "$(IN_RUST)" not in l:
                    fail("gates-wired", "target %s runs cargo outside the wrapper: %r" % (t, l[:70]))
    for t, (pre, rec) in tg.items():
        if t != "fetch" and any("RUST_NETWORK=bridge" in l for l in rec):
            fail("gates-wired", "target %s asks for network: only fetch (and the audit script) may" % t)
    if "RUST_NETWORK=bridge" in nocomment(raw("gates/run-tests.sh") or ""):
        fail("gates-wired", "gates/run-tests.sh asks for network: the tests run offline")

# ---- tests-judged ---------------------------------------------------------------------------------------------------------------------
@rule("tests-judged")
def _():
    t = nocomment(need("tests-judged", "gates/run-tests.sh") or "")
    m = re.search(r"^MIN_TESTS=(\d+)$", t, re.M)
    if not m or int(m.group(1)) < 1:
        fail("tests-judged", "MIN_TESTS must be a number of at least 1 (the count floor)")
    for tok, why in (('"$unit/gates/in-rust.sh" cargo test --workspace --locked', "the suite runs through the wrapper, the whole workspace, locked"),
                     ('"$ignored" != 0', "an ignored test fails the gate"), ('"$failed" != 0', "a failed test fails the gate"),
                     ('"$passed" -lt "$MIN_TESTS"', "fewer passed tests than the floor fails the gate"), ('"$binaries" -lt 1', "no verdict line at all fails the gate"),
                     ('[ "$rc" = 0 ] ||', "cargo test's own exit code is judged first"), ("test result: ", "the summary lines are parsed"), ("exit 1", "a bad verdict exits non-zero")):
        if tok not in t:
            fail("tests-judged", "gates/run-tests.sh lost: %s (`%s` missing)" % (why, tok))

# ---- audit-gate -----------------------------------------------------------------------------------------------------------------------
@rule("audit-gate")
def _():
    a = nocomment(need("audit-gate", "gates/audit.sh") or "")
    for tok, why in (('RUST_NETWORK=bridge "$unit/gates/in-rust.sh" cargo deny --locked check', "cargo deny runs over the locked tree through the wrapper, with network"),
                     ("|| {", "a non-zero cargo-deny exit is handled"), ("exit 1", "a failure exits non-zero"),
                     ("'^advisories ok, bans ok, licenses ok, sources ok$'", "the clean verdict of all four checks is required"),
                     ('!= 1', "no verdict line fails the gate"), ("could not be fetched", "an offline run says why it failed")):
        if tok not in a:
            fail("audit-gate", "gates/audit.sh lost: %s (`%s` missing)" % (why, tok))
    if re.search(r"\|\|\s*(true|:)\b|--disable-fetch|--offline|--exclude\b", a) or re.search(r"cargo deny\b[^\n]*\bcheck\s+(?:advisories|bans|licenses|sources)\b", a):
        fail("audit-gate", "gates/audit.sh narrows the check (`check <one kind>`, --disable-fetch, --offline, --exclude) or swallows its status")
    cfg = tomllib.loads(need("audit-gate", "deny.toml") or "")
    adv, lic, src = cfg.get("advisories", {}), cfg.get("licenses", {}), cfg.get("sources", {})
    if adv.get("version") != 2 or lic.get("version") != 2:
        fail("audit-gate", "deny.toml must use `version = 2` in [advisories] and [licenses]")
    if adv.get("yanked") != "deny" or adv.get("unmaintained") != "all" or adv.get("unsound") != "all":
        fail("audit-gate", "deny.toml [advisories] must set yanked = \"deny\", unmaintained = \"all\" and unsound = \"all\"")
    if adv.get("ignore"):
        fail("audit-gate", "deny.toml [advisories] ignore is not empty: a waiver is a reviewed change with its reason, and there is none today")
    if "severity-threshold" in adv or "git-fetch-with-cli" in adv and adv.get("git-fetch-with-cli") is False:
        fail("audit-gate", "deny.toml [advisories] weakens the audit")
    if src.get("unknown-registry") != "deny" or src.get("unknown-git") != "deny" or src.get("allow-git"):
        fail("audit-gate", "deny.toml [sources] must deny unknown registries and git sources and allow no git source")
    if src.get("allow-registry") != ["https://github.com/rust-lang/crates.io-index"]:
        fail("audit-gate", "deny.toml [sources] allow-registry must be crates.io only")
    al = lic.get("allow", [])
    if not al or any("*" in x or x in ("", "0BSD-or-anything") for x in al) or lic.get("exceptions") or lic.get("clarify"):
        fail("audit-gate", "deny.toml [licenses] must be a plain allow list (no wildcard, no exception, no clarification)")
    if cfg.get("bans", {}).get("wildcards") != "deny":
        fail("audit-gate", "deny.toml [bans] must deny wildcard dependencies")

# ---- workflow-shape -------------------------------------------------------------------------------------------------------------------
WF_PATHS = ["Cargo.toml", "Cargo.lock", "rust-toolchain.toml", "rustfmt.toml", "clippy.toml", "deny.toml", "Makefile", "image.lock", "image/**", "src/**", "crates/**",
            "tests/**", "gates/**", "observability/**", "registries/**", "production.yaml", ".github/workflows/rust-unit.yml"]
@rule("workflow-shape")
def _():
    t = need("workflow-shape", ".github/workflows/rust-unit.yml") or ""
    c = nocomment(t)
    uses = re.findall(r"^\s*-?\s*uses:\s*(\S+)", c, re.M)
    if not uses:
        fail("workflow-shape", "no `uses:` line at all (the checkout is missing)")
    for u in uses:
        if not re.fullmatch(r"[\w.-]+/[\w./-]+@[0-9a-f]{40}", u):
            fail("workflow-shape", "action %r is not pinned by a 40-hex commit SHA" % u)
    if len(re.findall(r"^permissions:\n  contents: read\s*$", c, re.M)) != 1 or re.search(r"^[ \t]+(?:permissions:|\w+: write)", c, re.M) or re.search(r"\bwrite-all\b|\bwrite\b\s*$", c, re.M):
        fail("workflow-shape", "the only permission must be a top-level `contents: read` (no job-level permissions, nothing writable)")
    if re.search(r"^\s*schedule:|\bcron:", c, re.M):
        fail("workflow-shape", "the workflow defines a schedule: scheduled CI is off in this repository family")
    if re.search(r"\$\{\{\s*secrets\.|\bsecrets:\s|pull_request_target|workflow_run|self-hosted", c):
        fail("workflow-shape", "the workflow references secrets, pull_request_target, workflow_run or a self-hosted runner")
    if re.search(r"\$\{\{\s*(?:github\.(?:event\.[^}]*|head_ref)|inputs\.[^}]*)\s*\}\}", re.sub(r"(?m)^\s+(?:working-directory|group|path|key):.*$", "", re.sub(r"(?ms)^\s+env:\n(?:\s+\w+:.*\n)+", "", c))):
        fail("workflow-shape", "an untrusted expression (event/head_ref/inputs) is interpolated outside env: and the permitted keys: script injection")
    blocks = {}
    for ev in ("pull_request", "push"):
        m = re.search(r"^  %s:\n(?:    branches:.*\n)?    paths:\n((?:      - \"[^\"\n]+\"\n)+)" % ev, t, re.M)
        if not m:
            fail("workflow-shape", "trigger %s has no paths filter (every PR would run, or none would)" % ev); continue
        blocks[ev] = re.findall(r'"([^"]+)"', m.group(1))
        miss = [p for p in WF_PATHS if p not in blocks[ev]]
        if miss:
            fail("workflow-shape", "the %s paths filter lacks %s: a change to them would not run the gates" % (ev, ", ".join(miss)))
    if len(re.findall(r"^  (?:pull_request|push|workflow_call):", t, re.M)) != 3 or re.search(r"^on:[ \t]*[\[\w]", t, re.M):
        fail("workflow-shape", "the triggers must be exactly pull_request, push (main) and workflow_call")
    runs = re.findall(r"^\s+run:\s*(.+)$", c, re.M)
    for want_ in ("make image", "make fetch", "make gates"):
        if want_ not in runs:
            fail("workflow-shape", "no step runs `%s`" % want_)
    if [r for r in runs if r.startswith("make")] != ["make image", "make fetch", "make gates"]:
        fail("workflow-shape", "the make steps must be image, fetch, gates in that order")
    if re.search(r"continue-on-error|\|\|\s*true|if:\s*(always|failure)\(\)", c):
        fail("workflow-shape", "a step can fail without failing the job (continue-on-error, `|| true`, always())")
    if re.search(r"actions/cache@", c):
        fail("workflow-shape", "actions/cache@ both restores and saves at the end of the job, after the gates ran unit code: use actions/cache/restore and actions/cache/save")
    ci, sv, fe, gt = c.find("actions/cache/restore@"), c.find("actions/cache/save@"), c.find("run: make fetch"), c.find("run: make gates")
    if not (0 <= ci < fe < sv < gt):
        fail("workflow-shape", "the cache must be restored before `make fetch`, saved right after it and before `make gates` (the save sits before any unit code runs)")
    if "persist-credentials: false" not in c:
        fail("workflow-shape", "the checkout keeps the token in the work tree (persist-credentials: false is missing)")

# ---- recovery-rules -------------------------------------------------------------------------------------------------------------------
def pos(code, *toks):
    ps = [code.find(t) for t in toks]
    return ps if all(p >= 0 for p in ps) and ps == sorted(ps) else None
@rule("recovery-rules")
def _():
    app = strip_rs(need("recovery-rules", "crates/app/src/ledger.rs") or "", True)
    dom = strip_rs(need("recovery-rules", "crates/domain/src/recovery.rs") or "", True)
    boot = strip_rs(need("recovery-rules", "crates/platform/src/boot.rs") or "", True)
    main = strip_rs(need("recovery-rules", "src/main.rs") or "", True)
    http = strip_rs(need("recovery-rules", "crates/adapter/src/http.rs") or "", True)
    rec = fn_body(app, "recover") or ""
    if not rec:
        fail("recovery-rules", "Ledger::recover is not found")
    elif not pos(rec, "compare_exchange(", "RecoveryState::Unrecovered.code()", "RecoveryState::Recovering.code()", "if let Err(seen) = claimed", "RecoverError::NotAllowed", "self.rebuild()"):
        fail("recovery-rules", "recover does not claim `Unrecovered -> Recovering` atomically (compare_exchange) and refuse with NotAllowed BEFORE the journal is read (once only, never after a command, a failure or a first recovery)")
    if rec and not re.search(r"Err\(_\)\s*=>\s*\(RecoveryState::Failed,", rec) or rec and not re.search(r"Ok\(\(\)\)\s*=>\s*\(RecoveryState::Recovered,", rec):
        fail("recovery-rules", "recover does not end in Recovered on success and Failed (terminal) on any error")
    if rec and (rec.find(".store(") < 0 or rec.find(".store(") < rec.find("self.rebuild()")):
        fail("recovery-rules", "the service is marked Recovered/Failed before the journal was rebuilt")
    reb = fn_body(app, "rebuild") or ""
    if not pos(reb, "read_all()", "recover(&entries)", "self.store", ".update("):
        fail("recovery-rules", "rebuild does not read the journal, recover EVERY entry, and only then install the rebuilt state (all or nothing)")
    if "RecoverError::Corrupt" not in reb or "RecoverError::Journal" not in reb:
        fail("recovery-rules", "rebuild does not map a corrupt journal and an unreadable journal to their own errors")
    rd_ = fn_body(app, "ready") or ""
    if "self.recovery.load(Ordering::SeqCst) == RecoveryState::Recovered.code()" not in rd_:
        fail("recovery-rules", "Ledger::ready is not the POSITIVE test `state == Recovered`")
    rq = fn_body(app, "require_recovered") or ""
    if "self.ready()" not in rq or "LedgerError::NotRecovered" not in rq:
        fail("recovery-rules", "require_recovered does not refuse with NotRecovered unless ready()")
    snap = fn_body(app, "snapshot") or ""
    run = fn_body(app, "run") or ""
    if not snap.lstrip().split("{", 1)[-1].lstrip().startswith("self.require_recovered()?;") or not run.split("{", 1)[-1].lstrip().startswith("self.require_recovered()?;"):
        fail("recovery-rules", "snapshot and the command path (run) must call require_recovered() first: nothing is served before recovery succeeded")
    dd = fn_body(dom, "recover") or ""
    if not dd:
        fail("recovery-rules", "domain recover is not found")
    else:
        if ".iter().enumerate()" not in dd:
            fail("recovery-rules", "domain recover does not walk the entries with their index")
        if re.search(r"\bcontinue\b|unwrap_or|\.or\(|\.or_else\(|\.ok\(\)\s*\?|\.flatten\(\)|filter_map", dd.replace("EventId::new(&entry.id).ok()", "")):
            fail("recovery-rules", "domain recover skips, defaults or swallows an entry: every entry must apply or fail recovery")
        for tok, what in (("Kind::parse(&entry.kind)", "an unknown kind name (never defaulted)"), ("return Err(fail(Fault::Malformed))", "a malformed entry"),
                          ("Ok(Outcome::Duplicate) => return Err(fail(Fault::Repeated))", "a repeated id"), ("DomainError::IdConflict) => return Err(fail(Fault::Repeated))", "an id reused with other content"),
                          ("Err(_) => return Err(fail(Fault::Refused))", "an entry the rules refuse")):
            if tok not in dd:
                fail("recovery-rules", "domain recover does not fail recovery for %s (`%s` missing)" % (what, tok))
        if "Ok(state)" not in dd or "let mut state = State::new()" not in dd:
            fail("recovery-rules", "domain recover does not rebuild from an empty state and return it only after every entry (no partial state)")
    disp = fn_body(dom[dom.find("impl fmt::Display for RecoveryError"):], "fmt") if "impl fmt::Display for RecoveryError" in dom else None
    if not disp or '"journal is corrupt: entry {}"' not in disp or "self.index" not in disp or "(id {id})" not in disp or re.search(r"units|amount|balance|\.kind\b", disp):
        fail("recovery-rules", "the recovery message must name the index and the id and never an amount (units, balance, kind)")
    if "pub id: Option<String>" in dom or "pub units" in dom.split("pub struct RecoveryError")[-1][:200]:
        fail("recovery-rules", "RecoveryError exposes its fields: only the accessors may")
    if "id: id.as_ref().map(|i| i.as_str().to_string())" not in dd:
        fail("recovery-rules", "the id of a failed entry is not carried only when it is itself a valid id")
    for tok in ("ledger.recover().map_err(BootError)", 'format!("recovery refused: {}", self.0)', ".replace(['\\n', '\\r'], \" \")"):
        if tok not in boot:
            fail("recovery-rules", "boot::recover_or_refuse does not run the one recovery and report a refusal as ONE stderr line `recovery refused: ...` (`%s` missing)" % tok)
    if not pos(main, "boot::recover_or_refuse(", "Server::bind("):
        fail("recovery-rules", "src/main.rs does not recover BEFORE it binds the listener")
    if "return Ok(Ended::Refused(e))" not in main:
        fail("recovery-rules", "src/main.rs does not end the process on a refused recovery")
    if "Route::Ready if self.ledger.ready() =>" not in http or not re.search(r'Route::Ready\s*=>\s*Reply::text\("readyz",\s*503', http):
        fail("recovery-rules", "/readyz is not 200 only when ledger.ready() (positive test) and 503 otherwise")
    tests = {"crates/domain/tests/recovery.rs": ["any_corrupted_entry_fails_recovery_naming_its_index_and_id", "an_unknown_event_kind_is_an_error_not_a_default",
                                                 "recovery_returns_no_partial_state_and_stops_at_the_first_bad_entry", "replay_applies_every_entry_with_no_window_bounding_it"],
             "crates/app/tests/recovery.rs": ["nothing_is_served_before_recovery_and_nothing_changes", "recovery_runs_once_and_a_second_call_is_refused_without_disturbing_anything",
                                              "a_corrupt_entry_fails_recovery_naming_index_and_id_and_never_serves", "recovery_is_not_retried_after_a_failure"],
             "tests/recovery_startup.rs": ["before_recovery_the_service_is_live_but_not_ready_and_serves_nothing", "after_a_failed_recovery_readiness_stays_false_and_liveness_stays_true",
                                           "a_refused_recovery_has_its_own_exit_code_and_one_stderr_line_with_index_and_id"]}
    for f, names in tests.items():
        code = strip_rs(raw(f) or "")
        for nm in names:
            if not re.search(r"#\[test\]\s*fn\s+%s\b" % nm, code):
                fail("recovery-rules", "%s lacks the test %s" % (f, nm))

# ---- placement + copy (module tree only) ----------------------------------------------------------------------------------------------
MODULE = os.path.isfile(os.path.join(D, "module.json"))
@rule("placement")
def _():
    if not MODULE:
        return
    import json
    m = json.loads(need("placement", "module.json") or "{}")
    pl, ex = m.get("placement", {}), m.get("exclude", [])
    if pl.get(".github/**") != "unit" or pl.get(".github/workflows/rust-unit.yml") is not None:
        fail("placement", "module.json must place .github/** in the unit (like service-go: the monorepo root's own workflow runs each unit, and its parity check reads this directory)")
    for k in ("gates/**", "image.lock", "image/**", "deny.toml"):
        if pl.get(k) != "unit":
            fail("placement", "module.json does not place %s in the unit: an assembled unit would lack a gate file" % k)
    if "scripts/**" not in ex:
        fail("placement", "module.json must exclude scripts/** (the module's own check and selftest are not part of a unit)")
    if "scripts/**" in pl:
        fail("placement", "module.json places scripts/** in the unit")
@rule("copy")
def _():
    if not MODULE:
        return
    a, b = raw("scripts/service-rust-check.sh"), raw("gates/unit-check.sh")
    if a is None or a != b:
        fail("copy", "scripts/service-rust-check.sh and gates/unit-check.sh are not byte-identical (the unit's copy is what `make rules` runs)")

# ---- self-count -----------------------------------------------------------------------------------------------------------------------
if not ONLY:
    for r in RULES:
        if r != "self-count" and r not in END:
            fail("self-count", "rule %s did not reach its end" % r)
if FAILS:
    print("service-rust-check: FAIL %d" % len(FAILS)); sys.exit(1)
print("service-rust-check: ok")
PYCHECK
