#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan.sh PATH... -- scan EXACTLY the files a CI upload-artifact step will publish, before it does.
# The repo is public, so every run artifact is downloadable by anyone (selftest shard evidence, fast-lines,
# .prod/evidence/*.json). The PATHs are the same lines the upload step lists (globs expand here, hidden files included).
# It runs the pinned gitleaks (the repo's .gitleaks.toml on top of the defaults) over a copy of exactly those files, then a
# grep for env-dump residue: a runner token name or value (GITHUB_TOKEN, ACTIONS_RUNTIME_TOKEN, ghs_/ghp_ values) and a
# PEM PRIVATE KEY header (a certificate and a PGP public key are public by design: RFC 5280, RFC 4880). NEVER prints a matched value: only file, line and rule.
# Threat model / scope (closed 2026-12-21 after 3 rounds on the archive parsers): the scanner refuses any non-canonical archive (a hidden, orphan, trailing or
# mismatched byte the unpacker would not account for), and findings win over refusal (a raw-scanned key is rc 1, a refusal alone is rc 2). Further parser
# differentials that need a hand-crafted hostile archive are OUT OF SCOPE.
# Recall (p374, notes/cycles/2026-12-17-scan-recall.md): before either pass, (1) tar/tgz/zip (any nesting up to ARTIFACT_SCAN_MAX_DEPTH, default 4) are
# UNPACKED into the scan tmp under opaque names (an entry name is never a path, so a zip-slip name cannot write outside; an absolute path or a `..`
# component is REFUSED), capped by ARTIFACT_SCAN_MAX_BYTES (1 GiB written) and ARTIFACT_SCAN_MAX_ENTRIES (100000); symlinks, hardlinks and devices are
# never created. (3) a normalised shadow copy of every text file (backslash continuations and adjacent quoted-string concatenations joined) and (4) a
# decoded shadow (base64 runs of 40+ chars replaced in place by their decoded text, two rounds, so JSON and k8s `data:` keep their key context) are
# scanned by both passes too (p410: a base64 block WRAPPED at a fixed width is joined before decoding; a zip entry's extra field and comment are staged on their own lines). A finding in an unpacked entry or a shadow carries `entry=` / `shadow=` after the rule.
# Fail closed (p374 validator): a PATH is literal when it exists (spaces ok), else a glob; a directory is scanned recursively; a broken link / special file /
# unlistable dir, an archive format it cannot unpack (zstd, 7z, rar, lz4, cpio, ar, cab, rpm... by magic bytes;
# a zip with a preamble IS unpacked), a file over ARTIFACT_SCAN_SHADOW_MAX (unless ARTIFACT_SCAN_ALLOW_PARTIAL=1) and a grep error are exit 2. A binary file
# gets the base64-decoded shadow too.
# Encodings covered: raw text, UTF-16 LE/BE and UTF-32 LE/BE (printable runs of 8+, and a BOM decodes the whole file), base64 (standard and URL-safe, runs of
# 40+, two rounds), tar/tgz/zip/gz/bz2/xz. Every decompression layer (gz, bz2, xz as well as tar and zip) counts as one level toward ARTIFACT_SCAN_MAX_DEPTH, except that a gz/bz2/xz whose content is a tar counts together with that tar as ONE level (tar.gz = 1); over it is exit 2.
# NOT covered, by design (a scan of these would need a guess per encoding and would flag noise; do not read this scanner as covering them): hex-encoded values,
# base32, a reversed string, a value split by NULs or other bytes INSIDE the key itself, a UTF-16/32 file whose key is shorter than 8 characters and has no BOM,
# and any cipher or custom obfuscation. zstd, 7z, rar and the like are refused (exit 2), never scanned.
# ARTIFACT_SCAN_MAX_ENTRIES bounds the entries INSIDE archives only (the zip-bomb shape). A plain file in a scanned directory is not an entry: the upload step chose
# that listing itself, every file is bounded by its bytes (ARTIFACT_SCAN_MAX_BYTES charges every staged copy) and the work is linear in them.
# exit 0 clean, 1 finding, 2 cannot scan (no gitleaks; nothing scanned; an encrypted, corrupt, unsafe, unsupported or over-cap archive): fail closed,
# the upload step is gated on it.
set -uo pipefail
# ARTIFACT_SCAN_MAX_SECONDS (default 300): wall-time cap for the WHOLE scan (staging, unpack + shadows, gitleaks, the env-dump grep and the reporters): prep.py
# gets what is left of it by an alarm, and every later stage runs under a process-group timeout on what remains. Over it is exit 2
# ("scan exceeded N s; result incomplete"), never a partial pass. An integer 1..86400; anything else (also an empty value) is exit 2.
MAXS="${ARTIFACT_SCAN_MAX_SECONDS-300}"
if ! [[ "$MAXS" =~ ^[0-9]{1,5}$ ]] || (( 10#$MAXS < 1 || 10#$MAXS > 86400 )); then
  echo "artifact-secret-scan: ARTIFACT_SCAN_MAX_SECONDS must be an integer 1..86400 (fail closed)" >&2; exit 2
fi
export ARTIFACT_SCAN_MAX_SECONDS=$((10#$MAXS))
exec 3>&2
SECONDS=0   # the whole-scan clock; budget_left is what remains of the cap
budget_left() { local l=$(( ARTIFACT_SCAN_MAX_SECONDS - SECONDS )); (( l < 1 )) && l=1; echo "$l"; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$here/.."
CFG="${SECRET_RULES_CONFIG:-$ROOT/.gitleaks.toml}"
# the PINNED gitleaks only (scripts/pinned-tool.sh: a host binary at another version is refused, never used); rc 3 = none at all
GL=$(bash "$here/pinned-tool.sh" gitleaks 2>"${TMPDIR:-/tmp}/.ass-pin.$$"); pin_rc=$?
[[ $pin_rc -eq 0 ]] || { GL=""; cat "${TMPDIR:-/tmp}/.ass-pin.$$" >&2; }; rm -f "${TMPDIR:-/tmp}/.ass-pin.$$"
if [[ -z "$GL" && $pin_rc -eq 3 && "${ARTIFACT_SCAN_FETCH_GITLEAKS:-}" == 1 ]]; then
  # a job with no Go and no tool cache (attest): fetch the pinned release, sha256 checked BEFORE it is unpacked (same pin as pr.yaml).
  fd="$(mktemp -d)"; gl_sha=5bc41815076e6ed6ef8fbecc9d9b75bcae31f39029ceb55da08086315316e3ba
  if bash "$here/fetch-pinned.sh" "https://github.com/gitleaks/gitleaks/releases/download/v8.21.2/gitleaks_8.21.2_linux_x64.tar.gz" "$gl_sha" "$fd/gl.tgz" >&2 \
     && tar -xzf "$fd/gl.tgz" -C "$fd" gitleaks; then GL="$fd/gitleaks"; fi
fi
if [[ -z "$GL" || ! -x "$GL" ]]; then echo "artifact-secret-scan: gitleaks not found (fail closed)" >&2; exit 2; fi
[[ $# -gt 0 ]] || { echo "usage: artifact-secret-scan.sh PATH..." >&2; exit 2; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir "$T/up"
shopt -s nullglob dotglob
# The copy gets a NEUTRAL name: gitleaks' default path allowlist (images, go.sum, lockfiles, vendored dirs, gitleaks.toml) must never apply to an
# artifact, so the uploaded name is not kept; map/orig() carry it back into the report. (p376's scripts/pinned-tool.sh is where gitleaks should be
# resolved once it lands; TODO: use it here instead of the PATH / GOPATH lookup above.)
# One Python process stages every file (p374 speed: a per-file mkdir + cp + artname subshell was 26 s of a 64 s run over 1500 files); bash only
# expands the globs (dotglob, hidden files included) and hands the list over NUL-separated.
# A PATH is taken LITERALLY when it exists (a space or a glob character in a real name is part of the name), else it is a glob pattern
# expanded with IFS empty (no word splitting). A directory is scanned recursively (what upload-artifact publishes); anything that exists but is
# neither a file nor a directory (broken symlink, fifo) or cannot be listed is REFUSED. A GLOB (a PATH with * ? [ that does not exist) matching nothing
# scans nothing, exit 0 (the workflow lists optional files; the upload's if-no-files-found owns that); a LITERAL path that does not exist (not even as a dangling link), or an empty
# directory given literally, is likewise scanned as nothing, exit 0, with a stderr note: the step scans exactly what the upload would upload.
files=(); oldifs=$IFS; di=0
for p in "$@"; do
  isg=0; [[ "$p" == *[*?[]* ]] && isg=1
  if [[ -e "$p" || -L "$p" ]]; then cands=("$p"); else cands=(); fi   # mut:split
  if [[ $isg == 1 || ${#cands[@]} == 0 ]]; then   # a glob PATH adds its expansion to a same-named literal (a file really called *.log must not hide other.log)
    IFS=
    # shellcheck disable=SC2206 # intentional: PATH is a glob, expanded unquoted with IFS empty so a space in it is kept
    exp=($p); IFS=$oldifs
    for e in ${exp[@]+"${exp[@]}"}; do
      if [[ -e "$e" || -L "$e" ]] && [[ "$e" != "${cands[0]:-}" ]]; then cands+=("$e"); fi
    done
  fi
  [[ ${#cands[@]} -gt 0 || $isg == 1 ]] || echo "artifact-secret-scan: note: $p does not exist, so the upload publishes nothing for it: scanned as nothing" >&2   # mut:literal
  for f in ${cands[@]+"${cands[@]}"}; do
    if [[ -d "$f" ]]; then
      di=$((di+1))
      find -L "$f" ! -type f ! -type d -print -quit > "$T/dir.odd" 2>/dev/null; [[ ! -s "$T/dir.odd" ]] || { echo "artifact-secret-scan: directory $f holds a broken link or special file: cannot scan (fail closed)" >&2; exit 2; }   # mut:dirodd
      find -L "$f" -type f -print0 > "$T/dir.$di" 2>"$T/dir.err" || { echo "artifact-secret-scan: cannot list directory $f (fail closed)" >&2; exit 2; }
      [[ ! -s "$T/dir.err" ]] || { echo "artifact-secret-scan: cannot list part of directory $f (fail closed)" >&2; exit 2; }
      [[ -s "$T/dir.$di" || "$p" != "$f" ]] || echo "artifact-secret-scan: note: directory $f is empty, so the upload publishes nothing for it: scanned as nothing" >&2   # mut:emptydir
      while IFS= read -r -d '' g; do files+=("$g"); done < "$T/dir.$di"
    elif [[ -f "$f" ]]; then files+=("$f")
    elif [[ -e "$f" || -L "$f" ]]; then echo "artifact-secret-scan: $f is neither a file nor a directory (broken link or special file): cannot scan (fail closed)" >&2; exit 2   # mut:special
    fi
  done
done
n=${#files[@]}
if [[ $n == 0 ]]; then echo "artifact-secret-scan: every PATH is a glob that matched nothing; nothing to scan"; exit 0; fi   # mut:empty
printf '%s\0' "${files[@]}" > "$T/list"
python3 -I -c '
import sys, os, shutil
up, lst, mp = sys.argv[1:4]
names = open(lst, "rb").read().split(b"\0")[:-1]
bad = 0
with open(mp, "w", errors="surrogateescape") as m:
    for i, raw in enumerate(names, 1):
        f = os.fsdecode(raw)
        d = os.path.join(up, str(i)); os.mkdir(d)
        nm = "artifact.p12" if f.lower().endswith((".p12", ".pfx")) else "artifact"   # mut:names
        try:
            shutil.copyfile(f, os.path.join(d, nm))   # mut:failopen
        except OSError as e:
            sys.stderr.write("artifact-secret-scan: cannot read %s: %s (fail closed)\n" % (f.encode("ascii", "backslashreplace").decode(), e.strerror))
            bad += 1
        m.write("%d\t%s\n" % (i, f))
staged = sum(1 for i in range(1, len(names) + 1) if any(os.path.isfile(os.path.join(up, str(i), x)) for x in os.listdir(os.path.join(up, str(i)))))
if bad or staged != len(names):   # mut:failclosed
    sys.stderr.write("artifact-secret-scan: staged %d of %d files (fail closed)\n" % (staged, len(names)))
    sys.exit(2)
' "$T/up" "$T/list" "$T/map" || { echo 'artifact-secret-scan: staging failed (fail closed)' >&2; exit 2; }
: > "$T/map2"
PREP="$T/prep.py"
cat > "$PREP" <<'PY'
import sys, os, re, shutil, base64, zipfile, tarfile, gzip, bz2, lzma, zlib, signal
up, T = sys.argv[1], sys.argv[2]
CAPS = int(os.environ["ARTIFACT_SCAN_MAX_SECONDS"])
LEFT = int(os.environ.get("ARTIFACT_SCAN_LEFT", CAPS))
def _late(sig, frm):
    sys.stderr.write("artifact-secret-scan: scan exceeded %d s; result incomplete (fail closed)\n" % CAPS); sys.stderr.flush(); os._exit(2)
signal.signal(signal.SIGALRM, _late)
signal.alarm(LEFT)   # mut:cap
MAXB = int(os.environ.get("ARTIFACT_SCAN_MAX_BYTES", 1 << 30))
MAXE = int(os.environ.get("ARTIFACT_SCAN_MAX_ENTRIES", 100000))
MAXD = int(os.environ.get("ARTIFACT_SCAN_MAX_DEPTH", 4))
SHMAX = int(os.environ.get("ARTIFACT_SCAN_SHADOW_MAX", 64 << 20))
DO_UNPACK = True   # mut:unpack
DO_NORM = True     # mut:norm
DO_B64 = True      # mut:b64
DO_STRINGS = True  # mut:dostrings
DO_LEAD = True     # mut:lead
DO_BE = True       # mut:be
DO_BOM = True      # mut:bom
DO_U32 = True      # mut:u32
DO_BOM32 = True    # mut:bom32
CHARGE = True      # mut:charge
def strings(s):
    b = s.encode("latin-1")
    out = [m.decode("latin-1") for m in re.findall(rb"[\x20-\x7e\t]{8,}", b)]
    out += [m.decode("utf-16le") for m in re.findall(rb"(?:[\x20-\x7e]\x00){8,}", b)]
    if DO_BE:   # UTF-16BE (also what macOS `iconv -t utf-16` writes after its FE FF BOM): the NUL comes first, so the LE pairs above lose the last character of a run
        out += [m.decode("utf-16be") for m in re.findall(rb"(?:\x00[\x20-\x7e]){8,}", b)]
    if DO_U32:   # UTF-32LE / UTF-32BE (BOM or not): three NULs per character, exact alignment, so no run loses a character
        out += [m.decode("utf-32le") for m in re.findall(rb"(?:[\x20-\x7e]\x00\x00\x00){8,}", b)]
        out += [m.decode("utf-32be") for m in re.findall(rb"(?:\x00\x00\x00[\x20-\x7e]){8,}", b)]
    # a BOM names the byte order: decode the whole file, newlines and short lines (under the 8-char run floor) included. FF FE 00 00 is a UTF-32LE BOM
    # AND a UTF-16LE BOM followed by a NUL: both readings are staged.
    if DO_BOM32 and b[:4] == b"\xff\xfe\x00\x00":
        out.append(b[4:].decode("utf-32le", "replace").encode("latin-1", "replace").decode("latin-1"))
    if DO_BOM32 and b[:4] == b"\x00\x00\xfe\xff":
        out.append(b[4:].decode("utf-32be", "replace").encode("latin-1", "replace").decode("latin-1"))
    if DO_BOM and b[:2] in (b"\xfe\xff", b"\xff\xfe"):
        out.append(b[2:].decode("utf-16be" if b[:2] == b"\xfe\xff" else "utf-16le", "replace").encode("latin-1", "replace").decode("latin-1"))
    return "\n".join(out) + "\n" if out else ""
class Refuse(Exception):
    pass
st = {"b": 0, "e": 0, "id": 0}
def charge(n, what):
    # every staged copy counts against the cap: the unpacked bytes, a plain top-level file, and each shadow body (the one-byte leading newline replaces the file in place)
    if not CHARGE:
        return
    st["b"] += n
    if st["b"] > MAXB:
        print("artifact-secret-scan: %s: uncompressed size over the cap of %d bytes (fail closed)" % (what, MAXB), file=sys.stderr); sys.exit(2)
mp = open(os.path.join(T, "map2"), "a")
def clean(x):
    return re.sub(r"[^\x20-\x7e]", "?", x)[:160]
def record(path, disp):
    mp.write("%s\tentry=%s\n" % (os.path.relpath(path, up), clean(disp)))
def bad_name(n):
    n = n.replace("\\", "/")
    return n.startswith("/") or re.match(r"^[A-Za-z]:", n) is not None or ".." in n.split("/")
def newpath(k, name):
    st["id"] += 1
    ext = ".p12" if name.lower().endswith((".p12", ".pfx")) else ""
    d = os.path.join(up, k, "x"); os.makedirs(d, exist_ok=True)
    return os.path.join(d, "e%07d%s" % (st["id"], ext))
def copy_limited(src, dst):
    with open(dst, "wb") as o:
        while True:
            b = src.read(1 << 20)
            if not b:
                break
            st["b"] += len(b)
            if st["b"] > MAXB:
                raise Refuse("uncompressed size over the cap of %d bytes" % MAXB)
            o.write(b)
def count_entry():
    st["e"] += 1
    if st["e"] > MAXE:
        raise Refuse("entry count over the cap of %d" % MAXE)
def sniff(path):
    with open(path, "rb") as f:
        h = f.read(512)
    if h[:4] in (b"PK\x03\x04", b"PK\x05\x06"):
        return "zip"
    if h[:2] == b"\x1f\x8b":
        return "gz"
    if h[:3] == b"BZh":
        return "bz2"
    if h[:6] == b"\xfd7zXZ\x00":
        return "xz"
    if h[257:262] == b"ustar":
        return "tar"
    # formats this scanner cannot unpack: REFUSED by magic bytes (never reported clean)
    for magic, nm in ((b"\x28\xb5\x2f\xfd", "zstd"), (b"7z\xbc\xaf\x27\x1c", "7z"), (b"Rar!\x1a\x07", "rar"), (b"LZIP", "lzip"),
                      (b"\x04\x22\x4d\x18", "lz4"), (b"\x1f\x9d", "compress"), (b"\x1f\xa0", "compress"), (b"!<arch>\n", "ar"), (b"MSCF", "cab"),
                      (b"xar!", "xar"), (b"\xed\xab\xee\xdb", "rpm"), (b"hsqs", "squashfs"), (b"sqsh", "squashfs"), (b"070701", "cpio"),
                      (b"070707", "cpio"), (b"070702", "cpio"), (b"\xc7\x71", "cpio")):
        if h.startswith(magic):   # mut:magic
            return "unsupported:" + nm
    if len(h) >= 4 and 0x50 <= h[0] <= 0x5f and h[1:4] == b"\x2a\x4d\x18":
        return "unsupported:zstd"
    try:
        if zipfile.is_zipfile(path):   # mut:preamble; a zip with a preamble (self-extracting): the end-of-central-directory record is what counts
            return "zip"
        if tarfile.is_tarfile(path):   # a v7 tar has no ustar magic; the header checksum decides
            return "tar"
    except OSError:
        pass
    return None
def zip_meta(i, k, d2):
    # a zip entry's EXTRA field and COMMENT are not file content, and the strings of the raw container glue the neighbouring bytes onto them (the next record's
    # "PK", the deflate stream): a value followed by one more printable byte loses its word boundary. Stage each TLV payload of the extra field, and the comment, on their own lines.
    parts = []
    ex, o = i.extra, 0
    while o + 4 <= len(ex):
        n = int.from_bytes(ex[o + 2:o + 4], "little")
        parts.append(ex[o + 4:o + 4 + n])
        o += 4 + n
    if o < len(ex):
        parts.append(ex[o:])
    parts.append(i.comment)
    body = b"\n".join(p for p in parts if p)   # mut:zipmeta
    if not body:
        return
    dst = newpath(k, d2 + " (zip extra/comment)")
    with open(dst, "wb") as o_:
        o_.write(body)
    charge(len(body), clean(d2))
    record(dst, d2 + " (zip extra/comment)")
def defer(msg):
    # a refusal that must not hide a finding: the raw bytes are scanned first, a finding is exit 1, and only a clean scan is then refused (exit 2)
    with open(os.path.join(T, "defer"), "a") as f:
        f.write(msg.replace("\n", " ") + "\n")
def zip_eocd(path):
    # the end-of-central-directory record must END the file: offset + 22 + comment length == size (trailing bytes after it are data no entry accounts for);
    # a ZIP64 locator is refused (this scanner reads the classic record only)
    import struct
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        n = min(size, 65557)
        f.seek(size - n)
        tail = f.read(n)
    j = len(tail)
    while True:
        j = tail.rfind(b"PK\x05\x06", 0, j)
        if j < 0:
            raise Refuse("zip end-of-central-directory record is missing or is not the end of the file (trailing data)")
        if j + 22 <= len(tail) and j + 22 + struct.unpack("<H", tail[j + 20:j + 22])[0] == len(tail):   # mut:zipeocd
            break
    if j >= 20 and tail[j - 20:j - 16] == b"PK\x06\x07":
        raise Refuse("zip64 archive (cannot be verified)")
    return size - len(tail) + j, struct.unpack("<I", tail[j + 12:j + 16])[0]
def zip_stream_ok(f, i, off):
    # the compressed bytes must be exactly one complete stream: no slack after it, and it must end (eof); decompress to nowhere, bounded by the declared size
    import bz2 as _bz2
    f.seek(off)
    data = f.read(i.compress_size)
    if len(data) != i.compress_size:
        raise Refuse("zip entry data is truncated")
    if i.compress_type == 0:
        if i.file_size != i.compress_size:
            raise Refuse("zip stored entry sizes disagree")
        return
    if i.compress_type == 8:
        d = zlib.decompressobj(-15)
    elif i.compress_type == 12:
        d = _bz2.BZ2Decompressor()
    else:
        raise Refuse("zip entry uses compression method %d (cannot be verified)" % i.compress_type)
    out = 0
    buf = data
    while True:
        chunk = d.decompress(buf, 1 << 16)
        out += len(chunk)
        if out > i.file_size:
            raise Refuse("zip entry inflates past its declared size")
        buf = d.unconsumed_tail if i.compress_type == 8 else b""
        if d.eof or (not chunk and not buf):
            break
    if not d.eof or d.unused_data:   # mut:zipslack
        raise Refuse("zip entry has slack bytes after its compressed stream, or the stream does not end")
def zip_contiguous(path, z, infos):
    # the local entries must tile the archive from the first one to the central directory: a gap is bytes no entry accounts for (a local entry the
    # central directory does not list, data between entries). A preamble BEFORE the first entry is the self-extracting shape and is scanned raw, but one
    # holding a local header signature is a hidden entry the scan cannot read; an empty central directory over any data before it is an orphan entry.
    import struct
    eocd, size_cd = zip_eocd(path)
    if eocd != z.start_dir + size_cd:
        raise Refuse("zip central directory does not end at the end record (junk or a zip64 record between)")
    if not infos:
        if eocd > 0:   # mut:zipempty
            raise Refuse("zip with an empty central directory carries data before it (orphan local entry)")
        return
    with open(path, "rb") as f:
        pos = None
        for i in sorted(infos, key=lambda x: x.header_offset):
            if pos is None and i.header_offset > 0:
                f.seek(0)
                pre = f.read(i.header_offset)
                at = pre.find(b"PK\x03\x04")
                while at >= 0:   # a plausible local header: a known method, not encrypted, its data inside the file (random text that merely starts with PK is raw-scanned instead)
                    hh = pre[at:at + 30]
                    if len(hh) == 30:
                        fl, me, _t, _d, _c, cs, _u, fn2, ex2 = struct.unpack("<HHHHIIIHH", hh[6:30])
                        if me in (0, 8, 12) and not fl & 1 and at + 30 + fn2 + ex2 + cs <= os.path.getsize(path):   # mut:zippre
                            raise Refuse("zip preamble holds a local entry the central directory does not list")
                    at = pre.find(b"PK\x03\x04", at + 1)
            if pos is not None and i.header_offset != pos:   # mut:zipgap
                raise Refuse("zip local entries are not contiguous (a gap or an orphan local header before %s)" % clean(i.filename))
            f.seek(i.header_offset)
            h = f.read(30)
            if len(h) < 30 or h[:4] != b"PK\x03\x04":
                raise Refuse("zip local header missing at the offset the central directory names")
            fn, ex = struct.unpack("<HH", h[26:30])
            lflag, lmeth, _lt, _ld, lcrc, lcs, lus = struct.unpack("<HHHHIII", h[6:26])
            if lflag != i.flag_bits or lmeth != i.compress_type:   # mut:zipcmpmeth
                raise Refuse("zip local header disagrees with the central directory (flags or method) for %s" % clean(i.filename))
            if not (i.flag_bits & 0x8) and (lcrc, lcs, lus) != (i.CRC, i.compress_size, i.file_size):   # mut:zipcmpsize
                raise Refuse("zip local header disagrees with the central directory (crc or sizes) for %s" % clean(i.filename))
            zip_stream_ok(f, i, i.header_offset + 30 + fn + ex)
            pos = i.header_offset + 30 + fn + ex + i.compress_size
            if i.flag_bits & 0x8:   # a data descriptor follows the data: [PK\x07\x08] crc, then two 4-byte or two 8-byte sizes
                f.seek(pos)
                d = f.read(4)
                sig = 4 if d == b"PK\x07\x08" else 0
                f.seek(pos + sig)
                crc = struct.unpack("<I", f.read(4).ljust(4, b"\0"))[0]
                wide = i.file_size > 0xFFFFFFFE or i.compress_size > 0xFFFFFFFE
                dcs, dus = struct.unpack("<QQ" if wide else "<II", f.read(16 if wide else 8).ljust(16 if wide else 8, b"\0"))
                if crc != i.CRC or dcs != i.compress_size or dus != i.file_size:
                    raise Refuse("zip data descriptor does not match its entry")
                pos += sig + 4 + (16 if wide else 8)
    if pos != z.start_dir:   # mut:zipgap
        raise Refuse("zip local entries do not end at the central directory (hidden entry or trailing data)")
def keep_raw(path, k, disp):
    # the container is unlinked after it is unpacked: keep its raw bytes (tar end-of-archive padding, PAX headers, a gzip FCOMMENT/FEXTRA/FNAME), charged against the cap
    st["b"] += os.path.getsize(path)
    if st["b"] > MAXB:
        raise Refuse("uncompressed size over the cap of %d bytes" % MAXB)
    raw = newpath(k, disp)
    shutil.copyfile(path, raw)
    record(raw, (disp or "archive") + " (raw container)")
def unpack(path, k, depth, disp, remove):
    kind = sniff(path)
    if kind is None:
        return False
    if kind.startswith("unsupported:"):
        raise Refuse("cannot scan archive format %s" % kind.split(":", 1)[1])
    if depth > MAXD:
        raise Refuse("archive nesting deeper than %d" % MAXD)
    if kind in ("gz", "bz2", "xz"):
        op = {"gz": gzip.open, "bz2": bz2.open, "xz": lzma.open}[kind]
        if remove:   # mut:rawall
            keep_raw(path, k, disp)
        dst = newpath(k, disp)
        with op(path, "rb") as s:
            copy_limited(s, dst)
        record(dst, (disp or "archive") + " (decompressed)")
        if remove:
            os.unlink(path)
        # a decompression layer counts toward MAXD like any archive layer (it re-entered at the SAME depth: 6 nested gz scanned, 3000 hit RecursionError),
        # EXCEPT a layer whose decompressed content is a tar: tar.gz is ONE level (a JVM image chain OCI tar > gz layer > tar > fat jar > nested jar must fit in 4).
        # gz-in-gz, xz-in-gz and a compressed stream that is not a tar still count every layer.
        d2 = depth if sniff(dst) == "tar" else depth + 1   # mut:tgz2
        unpack(dst, k, d2, disp, True)
        return True
    if kind == "tar":
        raw_kept = False
        if remove:   # mut:rawall
            keep_raw(path, k, disp)
            raw_kept = True
        with tarfile.open(path, "r:") as t:
            for m in t:
                count_entry()
                if bad_name(m.name):
                    raise Refuse("unsafe entry path (absolute or '..') in a tar")
                if not (m.isreg() or m.isdir() or m.issym() or m.islnk() or m.isdev() or m.isfifo()):   # mut:tartype
                    raise Refuse("unknown tar member type %r (its data would go unscanned)" % (m.type,))
                if not m.isreg():
                    continue
                dst = newpath(k, m.name)
                copy_limited(t.extractfile(m), dst)
                d2 = disp + "!" + m.name if disp else m.name
                record(dst, d2)
                unpack(dst, k, depth + 1, d2, True)
            # whatever follows the end-of-archive marker is not a member: it must be NUL padding and nothing else. Its bytes are scanned raw (the kept
            # container, or the top-level file itself); a finding there is exit 1 and only a clean scan is refused (defer)
            with open(path, "rb") as f:
                f.seek(t.offset if (raw_kept or not remove) else os.path.getsize(path))   # a nested tar whose raw bytes were not kept has no scanned tail to account for
                while True:
                    blk = f.read(1 << 16)
                    if not blk:
                        break
                    if blk.strip(b"\0"):   # mut:tartail
                        defer("%s: data after the tar end-of-archive marker" % clean(disp or "archive"))
                        break
    else:
        if remove:   # mut:rawzip
            st["b"] += os.path.getsize(path)   # the container is unlinked below: ALWAYS keep and scan its raw bytes (preamble, archive comment, orphan local entries), charged against the cap
            if st["b"] > MAXB:
                raise Refuse("uncompressed size over the cap of %d bytes" % MAXB)
            raw = newpath(k, disp)
            shutil.copyfile(path, raw)
            record(raw, (disp or "archive") + " (raw container)")
        with zipfile.ZipFile(path) as z:
            infos = z.infolist()
            if len(infos) + st["e"] > MAXE:
                raise Refuse("entry count over the cap of %d" % MAXE)
            for i in infos:
                if i.flag_bits & 0x1:
                    raise Refuse("encrypted zip entry (cannot be scanned)")
            try:
                zip_contiguous(path, z, infos)
            except Refuse as e:
                defer("%s: %s" % (clean(disp or "archive"), e))
            for i in infos:
                count_entry()
                if bad_name(i.filename):
                    raise Refuse("unsafe entry path (absolute or '..') in a zip")
                zip_meta(i, k, (disp + "!" + i.filename) if disp else i.filename)
                if i.is_dir():
                    if i.file_size > 0 or i.compress_size > 0:   # mut:zipdir
                        raise Refuse("zip directory entry carries data")
                    continue
                dst = newpath(k, i.filename)
                with z.open(i) as s:
                    copy_limited(s, dst)
                d2 = disp + "!" + i.filename if disp else i.filename
                record(dst, d2)
                unpack(dst, k, depth + 1, d2, True)
    if remove:
        os.unlink(path)
    return True
ORIG = dict(l.rstrip("\n").split("\t", 1) for l in open(os.path.join(T, "map"), errors="surrogateescape"))
for k in sorted(os.listdir(up), key=int):
    top = os.path.join(up, k)
    for name in os.listdir(top):
        p = os.path.join(top, name)
        if not DO_UNPACK or not os.path.isfile(p):
            continue
        try:
            charge(os.path.getsize(p), clean(ORIG.get(k, k)))   # the staged top-level file stays on disk beside whatever is unpacked from it
            unpack(p, k, 1, "", False)
        except Refuse as e:
            print("artifact-secret-scan: %s: %s (fail closed)" % (ORIG.get(k, k), e), file=sys.stderr); sys.exit(2)
        except (zipfile.BadZipFile, tarfile.TarError, OSError, EOFError, zlib.error, lzma.LZMAError, RecursionError,
                NotImplementedError, RuntimeError, ValueError, OverflowError) as e:
            print("artifact-secret-scan: %s: corrupt, unsupported or unreadable archive (%s) (fail closed)" % (ORIG.get(k, k), type(e).__name__), file=sys.stderr); sys.exit(2)
# shadows: text files only (no NUL in the first 8 KiB); a file over ARTIFACT_SCAN_SHADOW_MAX is noted, not skipped silently
CONCAT = re.compile(r"""(["'`])[ \t\r\n]*(?:(?:\+|\.\.|\.|&|\|\|)[ \t\r\n]*)?(["'`])""")   # mut:concat  (one whitespace run per side of the operator: the old two adjacent optional runs backtracked O(n^2) on a quote and a long run of blanks)
CONT = re.compile(r"\\\r?\n[ \t]*")
RUN = re.compile(r"[A-Za-z0-9+/_-]{40,}={0,2}")
def norm(s):
    return CONCAT.sub("", CONT.sub("", s))
def _text(r):
    r = r.rstrip("=").replace("-", "+").replace("_", "/")
    if len(r) % 4 == 1:
        r = r[:-1]
    try:
        b = base64.b64decode(r + "=" * (-len(r) % 4))
    except Exception:
        return None
    if len(b) < 8 or sum(1 for c in b if c in (9, 10, 13) or 32 <= c <= 126) < 0.97 * len(b):
        return None
    return b.decode("latin-1")
def _run(m):
    d = _text(m.group(0))
    return m.group(0) if d is None else d
# a base64 file WRAPPED at a fixed width (MIME 76, PEM 64, any other): a secret straddles the line breaks, so the lines of one block are joined before
# decoding. A block is 2+ whole lines of the base64 alphabet, all but the last of the SAME length (the last no longer; only it may carry '=' padding).
# A line of another kind (prose, a title, a line of another width) ends the block, and each maximal run of equal-width lines is joined and decoded on
# its own; a `data:...;base64,` prefix on the first line of a block is dropped. A block that does not decode as one text (the short last line dropped
# on a second try) falls back to the per-line runs.
BLINE = re.compile(r"^[ \t]*(?:data:[^,\n]*;base64,)?([A-Za-z0-9+/_-]{2,}={0,2})[ \t\r]*$")
def _join(ls):
    d = None
    if len({len(l) for l in ls[:-1]}) == 1 and len(ls[-1].rstrip("=")) <= len(ls[0]) and not any("=" in l for l in ls[:-1]):   # mut:wrap
        d = _text("".join(ls))
    return d
def b64(s):
    # working memory: the lines list is about one str object (~57 bytes) plus a pointer per line, on top of the text (already charged as a staged copy); that overhead is checked (not accumulated) against the byte cap
    if 65 * (s.count("\n") + 1) > MAXB:
        print("artifact-secret-scan: b64 working set over the cap of %d bytes (fail closed)" % MAXB, file=sys.stderr); sys.exit(2)   # mut:b64mem
    lines = s.split("\n"); out = []; i = 0; n = len(lines)
    while i < n:
        m = BLINE.match(lines[i])
        if m and len(m.group(1)) >= 16 and "=" not in m.group(1):
            w = len(m.group(1)); gs = [m.group(1)]; j = i + 1
            while j < n:
                mj = BLINE.match(lines[j])
                if not (mj and len(mj.group(1)) == w and "=" not in mj.group(1)):
                    break
                gs.append(mj.group(1)); j += 1
            if j < n:   # the final, shorter (or padded) line of the block
                mj = BLINE.match(lines[j])
                if mj and len(mj.group(1).rstrip("=")) < w:
                    gs.append(mj.group(1)); j += 1
            d = _join(gs) if len(gs) >= 2 else None
            if d is None and len(gs) >= 3 and j - 1 > i and len(gs[-1]) != w:
                d = _join(gs[:-1]); j -= 1   # the short last line was something else: join the equal-width run alone
            if d is not None:
                out.append(d); i = j; continue
            if j > i + 1:   # the block did not decode as a whole: decode each line ONCE, join each maximal run of decodable lines, the rest takes the per-line scan (linear)
                w = len(gs[0]); ok = [_text(g[:len(g) - len(g) % 4]) is not None for g in gs]
                if len(gs[-1]) != w and ok[-2 if len(gs) > 1 else 0]: ok[-1] = True   # the short last line rides with the run before it
                k = 0; m_ = len(gs)
                while k < m_:
                    if not ok[k]:
                        out.append(RUN.sub(_run, lines[i + k])); k += 1; continue   # mut:b64whole
                    e = k
                    while e < m_ and ok[e]: e += 1
                    d = _join(gs[k:e]) if e - k >= 2 else None
                    if d is None and e - k >= 3 and len(gs[e - 1]) != w and e == m_:
                        d = _join(gs[k:e - 1])   # the short last line was something else: the run before it alone
                        if d is not None: out.append(d); out.append(RUN.sub(_run, lines[i + e - 1])); k = e; continue
                    if d is None:
                        out.extend(RUN.sub(_run, l) for l in lines[i + k:i + e])
                    else:
                        out.append(d)
                    k = e
                i = j; continue   # mut:b64retry
        out.append(RUN.sub(_run, lines[i])); i += 1
    return "\n".join(out)
mp.flush()
DISP = dict(l.rstrip("\n").split("\t", 1) for l in open(os.path.join(T, "map2"), errors="surrogateescape"))
files = []
for dp, dn, fn in os.walk(up):
    for f in fn:
        files.append(os.path.join(dp, f))
for p in sorted(files):
    rel = os.path.relpath(p, up)
    k = rel.split(os.sep)[0]
    try:
        sz = os.path.getsize(p)
        with open(p, "rb") as f:
            head = f.read(8192)
        binary = b"\0" in head
        if sz > SHMAX:
            if os.environ.get("ARTIFACT_SCAN_ALLOW_PARTIAL") == "1":   # mut:partial
                print("artifact-secret-scan: note: %s over ARTIFACT_SCAN_SHADOW_MAX, no normalised/decoded shadow (the gitleaks and grep passes still run on it)" % clean(rel), file=sys.stderr)
                continue
            print("artifact-secret-scan: %s is over ARTIFACT_SCAN_SHADOW_MAX: only partially scanned (fail closed; ARTIFACT_SCAN_ALLOW_PARTIAL=1 accepts it)" % clean(DISP.get(rel) or ORIG.get(k, rel)), file=sys.stderr); sys.exit(2)
        s = open(p, "rb").read().decode("latin-1")
    except OSError:
        print("artifact-secret-scan: cannot read %s for the shadow pass (fail closed)" % clean(rel), file=sys.stderr); sys.exit(2)
    outs = []
    if DO_STRINGS:   # gitleaks may classify a file as binary (any signature of its own list) and skip it: stage the printable runs of EVERY file as plain text, no signature list of ours to fall behind
        st_ = strings(s)
        if st_:
            outs.append(("strings", st_))
    if DO_NORM and not binary:   # a binary file gets the decoded (base64) shadow too, bounded by ARTIFACT_SCAN_SHADOW_MAX; line joining is for text
        n = norm(s)
        if n != s:
            outs.append(("norm", n))
    if DO_B64:   # mut:binb64
        d1 = b64(s)
        if d1 != s:
            outs.append(("b64", d1))
            d2 = b64(d1)
            if d2 != d1:
                outs.append(("b64b64", d2))
    for tag, body in outs:
        charge(len(body), clean(DISP.get(rel) or ORIG.get(k, rel)) + " (" + tag + " shadow)")
        st["id"] += 1
        d = os.path.join(up, k, "s"); os.makedirs(d, exist_ok=True)
        sp = os.path.join(d, "s%07d.%s" % (st["id"], tag) + (".txt" if tag == "strings" else ""))
        with open(sp, "wb") as o:
            o.write(body.encode("latin-1"))
        mp.write("%s\t%s\n" % (os.path.relpath(sp, up), "shadow=%s of %s" % (tag, DISP.get(rel) or clean(os.path.basename(ORIG.get(k, rel))))))
mp.close()
# every staged body and every shadow gets a neutral leading newline: gitleaks treats a file that BEGINS with a binary signature (%PDF-, SQLite format 3, {\rtf1, %!PS ...)
# as binary and skips it, and a hand-kept list of those signatures falls behind. The reporter below subtracts that one line again.
if DO_LEAD:
    for dp, dn, fn in os.walk(up):
        for f in fn:
            fp = os.path.join(dp, f)
            with open(fp, "rb") as i, open(fp + ".lead", "wb") as o:
                o.write(b"\n")
                shutil.copyfileobj(i, o, 1 << 20)
            os.replace(fp + ".lead", fp)
PY
ARTIFACT_SCAN_LEFT="$(budget_left)" python3 -I "$PREP" "$T/up" "$T" || exit 2

# capd <cmd...>: run under a process-group wall-time limit of what is left of the whole-scan cap; rc 124 = over it
cat > "$T/capd.py" <<'PY'
import sys, os, signal, subprocess, time
p = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    rc = p.wait(timeout=float(sys.argv[1]))
except subprocess.TimeoutExpired:
    rc = 124
def kill():
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
kill()
p.wait()
t = time.time() + 10
while time.time() < t:
    try:
        os.killpg(p.pid, 0)
    except ProcessLookupError:
        break
    except PermissionError:
        pass
    kill(); time.sleep(0.05)
sys.exit(rc)
PY
capd() { python3 -I "$T/capd.py" "$(budget_left)" "$@"; local r=$?; if [[ $r == 124 ]]; then echo "artifact-secret-scan: scan exceeded $ARTIFACT_SCAN_MAX_SECONDS s; result incomplete (fail closed)" >&3; exit 2; fi; return "$r"; }   # mut:capd

fail=0
capd "$GL" detect --no-git --no-banner --ignore-gitleaks-allow --max-decode-depth 0 --redact --config "$CFG" --source "$T/up" --report-format json --report-path "$T/r.json" --exit-code 1 >/dev/null 2>&1
rc=$?
if [[ $rc == 1 ]]; then
  fail=1
  capd python3 -I - "$T/r.json" "$T/up" <<'PY' > "$T/hits"
import json, sys, os
for r in json.load(open(sys.argv[1])):
    print("%s\t%s\t%s\t%s" % (os.path.relpath(r["File"], sys.argv[2]), r.get("StartLine"), r.get("RuleID"), "gitleaks"))   # lines are corrected by the reporter (leading newline)
PY
elif [[ $rc != 0 ]]; then
  echo "artifact-secret-scan: gitleaks failed to run (rc=$rc): fail closed" >&2; exit 2
fi

# env-dump residue. -a: a binary file is scanned too. Output carries the line number only, never the match.
# env-dump-token-name: GITHUB_TOKEN is flagged only in a dump shape (p359, notes/cycles/2026-12-17-token-name-rule.md): NAME then an
# assignment or JSON key (`=` or `:`, quotes/backslashes/spaces allowed between) whose value does not start with `$` (a reference), or the
# k8s/docker name/value pair (either key order). A bare mention (prose, a commit message in attestation provenance, `${GITHUB_TOKEN}`,
# `secrets.GITHUB_TOKEN`) is not a leak; a real value is github-token-value's and gitleaks'. The other names stay unconditional.
Q="[]\"'\\\\]*"
gt="GITHUB_TOKEN${Q}[[:space:]]*([=:][[:space:]]*${Q}[^\$[:space:]\"'\\\\]|,[[:space:]]*${Q}value)"
# The pair shape in either key order (`{"value":..,"name":"GITHUB_TOKEN"}`, YAML `name: GITHUB_TOKEN`): the name as the VALUE of a `name` key.
nm="(^|[^A-Za-z0-9_])[Nn]ame${Q}[[:space:]]*[=:][[:space:]]*${Q}GITHUB_TOKEN"
declare -a pats=(
  "${gt}|${nm}|ACTIONS_RUNTIME_TOKEN|ACTIONS_ID_TOKEN_REQUEST|ACTIONS_CACHE_URL"
  '(^|[^A-Za-z0-9])gh[pousr]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{16,}'
  '-----BEGIN [A-Z ]*PRIVATE KEY'
)
names=(env-dump-token-name github-token-value pem-block)
for i in "${!pats[@]}"; do
  while IFS=: read -r path line; do
    [[ -n "$line" ]] || continue
    fail=1; printf '%s\t%s\t%s\t%s\n' "${path#"$T/up/"}" "$line" "${names[$i]}" grep >> "$T/hits"
  done < <(capd grep -arnE -e "${pats[$i]}" -- "$T/up" 2>"$T/grep.err.$i" | cut -d: -f1,2; echo "GREPRC=${PIPESTATUS[0]}" > "$T/grep.rc.$i")
  # grep exits 0 (match) or 1 (none); 2 is an error (unreadable file, bad pattern) and `| cut` used to swallow it
  grc="$(sed -n 's/^GREPRC=//p' "$T/grep.rc.$i" 2>/dev/null)"
  if [[ "$grc" != 0 && "$grc" != 1 ]]; then echo "artifact-secret-scan: the env-dump grep failed (rc=${grc:-unknown}): fail closed" >&2; exit 2; fi   # mut:grep
done
# one Python call turns every hit into its FINDING line (the per-finding awk lookups were two forks per finding)
if [[ -s "$T/hits" ]]; then capd python3 -I - "$T/map" "$T/map2" "$T/hits" <<'PY'
import sys
def tab(p):
    d = {}
    for l in open(p, errors="surrogateescape"):
        k, _, v = l.rstrip("\n").partition("\t")
        d.setdefault(k, v)
    return d
orig, disp = tab(sys.argv[1]), tab(sys.argv[2])
for l in open(sys.argv[3]):
    rel, line, rule, src = l.rstrip("\n").split("\t")
    line = str(max(int(line) - 1, 1)) if line.isdigit() else line   # every staged body starts with one neutral newline (prep.py)
    k = rel.split("/")[0]
    nt = disp.get(rel)
    print(("FINDING: %s:%s rule=%s (%s)%s" % (orig.get(k, ""), line, rule, src, " " + nt if nt else "")).encode("utf-8", "surrogateescape").decode("utf-8", "backslashreplace"), file=sys.stderr)
PY
fi
if [[ $fail != 0 ]]; then echo "artifact-secret-scan: FAIL, the upload would publish a secret (values withheld)" >&2; exit 1; fi   # mut:findwins
# findings win over refusal: only a scan that found nothing is refused for what it could not account for
if [[ -s "$T/defer" ]]; then
  while IFS= read -r l; do echo "artifact-secret-scan: $l (fail closed)" >&2; done < "$T/defer"
  exit 2
fi
echo "artifact-secret-scan: $n file(s) clean"
