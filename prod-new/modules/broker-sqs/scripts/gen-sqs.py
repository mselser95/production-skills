#!/usr/bin/env python3
"""gen-sqs.py - render sqs/elasticmq.conf and sqs/terraform/queues.auto.tfvars.json
from sqs/queues.yaml. Python stdlib only; run it with `python3 -I`.

  gen-sqs.py [--root DIR]            write the generated files
  gen-sqs.py [--root DIR] --check    write nothing; exit 1 if a file differs (diff-clean gate)

Exit: 0 ok, 1 stale/invalid definitions. Errors are `RULE: message` lines on stderr.

CWE-59 (docs/adr/0007-safe-file-writes.md, proposed): every read and write of a tree file goes through safe_dest, which
refuses a path whose directory resolves outside the root and a path that is itself a symlink.
ACCEPTED RESIDUAL: a check-then-write race (a directory swapped for a symlink between safe_dest and mkstemp/os.replace)
is NOT closed. Winning it needs a CONCURRENT process running as the same user; the threat model is a static malicious
branch, and a same-uid process can already rewrite this script. See ADR-0007.
ACCEPTED RESIDUAL: a hard link to a file outside the root is accepted as a read input: it cannot be told apart from a
regular file, and the input is only read. An existing non-regular path (FIFO, directory) is refused before any open.
"""
import json
import os
import re
import stat
import sys
import tempfile

FIELDS = {  # key -> type
    "name": str, "fifo": bool, "content_based_deduplication": bool,
    "visibility_timeout_seconds": int, "processing_p99_seconds": int,
    "message_retention_seconds": int, "dlq_message_retention_seconds": int,
    "receive_wait_time_seconds": int, "max_receive_count": int, "sse": str,
}
NAME_RE = re.compile(r"^[A-Za-z0-9_-]{1,70}$")  # the logical name; .fifo is added from `fifo`


class Bad(Exception):
    pass


def scalar(raw, where):
    raw = raw.strip()
    if raw in ("true", "false"):
        return raw == "true"
    if re.fullmatch(r"-?[0-9]+", raw):
        if not re.fullmatch(r"0|-?[1-9][0-9]*", raw):
            raise Bad("YAML-SUBSET: %s: integer %r has a leading zero or is -0" % (where, raw))
        return int(raw)
    if re.fullmatch(r"[A-Za-z0-9_.-]+", raw):
        return raw
    raise Bad("YAML-SUBSET: %s: unsupported value %r" % (where, raw))


def parse(text):
    queues, cur, seen_head = [], None, False
    for n, line in enumerate(text.splitlines(), 1):
        line = re.sub(r"(^|\s)#.*$", "", line).rstrip()
        if not line.strip():
            continue
        where = "line %d" % n
        if line == "queues:":
            if seen_head:
                raise Bad("YAML-SUBSET: %s: duplicate `queues:` header" % where)
            seen_head = True
            continue
        m = re.fullmatch(r"(  - |    )([a-z0-9_]+): (.+)", line)
        if not seen_head or not m:
            raise Bad("YAML-SUBSET: %s: expected `queues:` then `  - key: v` / `    key: v`" % where)
        if m.group(1) == "  - ":
            cur = {}
            queues.append(cur)
        elif cur is None:
            raise Bad("YAML-SUBSET: %s: key before the first `- `" % where)
        if m.group(2) in cur:
            raise Bad("YAML-SUBSET: %s: duplicate key %s" % (where, m.group(2)))
        cur[m.group(2)] = scalar(m.group(3), where)
    if not queues:
        raise Bad("SCHEMA: no queues")
    return queues


def validate(queues):
    names = set()
    for q in queues:
        nm = q.get("name", "?")
        for k, t in FIELDS.items():
            if k not in q:
                raise Bad("SCHEMA: %s: missing %s" % (nm, k))
            if type(q[k]) is not t:
                raise Bad("SCHEMA: %s: %s must be %s" % (nm, k, t.__name__))
        extra = set(q) - set(FIELDS)
        if extra:
            raise Bad("SCHEMA: %s: unknown keys %s" % (nm, sorted(extra)))
        if not NAME_RE.match(nm):
            raise Bad("NAME: %s: bad queue name (letters, digits, - _ ; no .fifo suffix, it comes from `fifo`)" % nm)
        if q["content_based_deduplication"] and not q["fifo"]:
            raise Bad("DEDUP: %s: content_based_deduplication needs a FIFO queue" % nm)
        if q["receive_wait_time_seconds"] != 20:
            raise Bad("LONG-POLL: %s: receive_wait_time_seconds must be 20" % nm)
        if not 1 <= q["max_receive_count"] <= 1000:
            raise Bad("REDRIVE: %s: max_receive_count must be 1..1000" % nm)
        if not 0 <= q["visibility_timeout_seconds"] <= 43200:
            raise Bad("VISIBILITY: %s: visibility_timeout_seconds must be 0..43200" % nm)
        if q["visibility_timeout_seconds"] < 6 * q["processing_p99_seconds"]:
            raise Bad("VISIBILITY: %s: visibility_timeout_seconds must be >= 6 x processing_p99_seconds" % nm)
        for k in ("message_retention_seconds", "dlq_message_retention_seconds"):
            if not 60 <= q[k] <= 1209600:
                raise Bad("RETENTION: %s: %s must be 60..1209600" % (nm, k))
        if q["dlq_message_retention_seconds"] <= q["message_retention_seconds"]:
            raise Bad("RETENTION: %s: DLQ retention must exceed the source retention" % nm)
        if q["sse"] != "sqs":
            raise Bad("SSE: %s: only sse: sqs is supported (kms needs a key ARN and kms IAM statements, not built yet)" % nm)
        for n2 in (nm, nm + "-dlq"):
            if n2 in names:
                raise Bad("DUPLICATE: queue name %s declared twice" % n2)
            names.add(n2)


def phys(nm, fifo):
    return nm + ".fifo" if fifo else nm


def expand(queues):
    """Physical queues for the emulator: every source followed by its same-type DLQ."""
    out = []
    for q in queues:
        base = {"fifo": q["fifo"], "visibility_timeout_seconds": q["visibility_timeout_seconds"],
                "receive_wait_time_seconds": q["receive_wait_time_seconds"],
                "content_based_deduplication": q["content_based_deduplication"]}
        dlq = phys(q["name"] + "-dlq", q["fifo"])
        out.append(dict(base, name=phys(q["name"], q["fifo"]), dlq_name=dlq, max_receive_count=q["max_receive_count"]))
        out.append(dict(base, name=dlq, dlq_name=None, max_receive_count=None))
    return out


def render_hocon(recs):
    o = ["# GENERATED by scripts/gen-sqs.py from sqs/queues.yaml. Do not edit.",
         "# ElasticMQ has no retention, SSE or redrive-allow setting: those are real-SQS only (terraform/).",
         'include classpath("application.conf")', "",
         "node-address {", '  protocol = http', '  host = localhost', '  port = 9324', '  context-path = ""', "}", "",
         "rest-sqs {", "  enabled = true", '  bind-port = 9324', '  bind-hostname = "0.0.0.0"', '  sqs-limits = strict', "}", "",
         "queues {"]
    for r in recs:
        o.append('  "%s" {' % r["name"])
        o.append("    defaultVisibilityTimeout = %d seconds" % r["visibility_timeout_seconds"])
        o.append("    receiveMessageWait = %d seconds" % r["receive_wait_time_seconds"])
        if r["fifo"]:
            o.append("    fifo = true")
            o.append("    contentBasedDeduplication = %s" % str(r["content_based_deduplication"]).lower())
        if r["dlq_name"]:
            o.append("    deadLettersQueue {")
            o.append('      name = "%s"' % r["dlq_name"])
            o.append("      maxReceiveCount = %d" % r["max_receive_count"])
            o.append("    }")
        o.append("  }")
    o.append("}")
    return "\n".join(o) + "\n"


def render_tfvars(queues):
    """The shape of infra-terraform's modules/sqs-queue variable `queues` (frozen contract): keyed by the
    logical name (no .fifo, no DLQ entries: the module builds `<name>-dlq` itself)."""
    return json.dumps({"queues": {q["name"]: {
        "fifo": q["fifo"],
        "content_based_deduplication": q["content_based_deduplication"],
        "visibility_timeout_seconds": q["visibility_timeout_seconds"],
        "receive_wait_time_seconds": q["receive_wait_time_seconds"],
        "message_retention_seconds": q["message_retention_seconds"],
        "max_receive_count": q["max_receive_count"],
        "dlq_message_retention_seconds": q["dlq_message_retention_seconds"],
        "sse": {"mode": q["sse"], "data_key_reuse_seconds": 300},
        "tags": {"monitor": "true"},
    } for q in queues}}, indent=2, sort_keys=True) + "\n"


def safe_dest(root, rel):
    """CWE-59: the path root/rel, refused when its parent resolves outside root or the file itself is a symlink."""
    top = os.path.realpath(root)
    dest = os.path.join(root, rel)
    parent = os.path.realpath(os.path.dirname(dest))
    if parent != top and not parent.startswith(top + os.sep):
        raise OSError("refusing %s: its directory resolves outside the root" % rel)
    if os.path.islink(dest):
        raise OSError("refusing %s: it is a symlink" % rel)
    try:
        mode = os.lstat(dest).st_mode
    except FileNotFoundError:
        return dest
    if not stat.S_ISREG(mode):  # a FIFO would hang a read, a directory would raise
        raise OSError("refusing %s: it is not a regular file" % rel)
    return dest


def write_safe(root, rel, text):
    """Write root/rel through safe_dest, via a temp file in the same directory and os.replace (never through a link)."""
    dest = safe_dest(root, rel)
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    dest = safe_dest(root, rel)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(dest), prefix=".gen-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(tmp, os.stat(dest).st_mode & 0o7777 if os.path.exists(dest) else 0o644)
        os.replace(tmp, dest)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def main(argv):
    root, check = None, False
    args = list(argv)
    while args:
        a = args.pop(0)
        if a == "--check":
            check = True
        elif a == "--root" and args:
            root = args.pop(0)
        else:
            sys.stderr.write("usage: gen-sqs.py [--root DIR] [--check]\n")
            return 2
    root = root or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "sqs")
    try:
        with open(safe_dest(root, "queues.yaml"), encoding="utf-8") as f:
            queues = parse(f.read())
        validate(queues)
    except (Bad, OSError) as e:
        sys.stderr.write("%s\n" % e)
        return 1
    recs = expand(queues)
    outs = {"elasticmq.conf": render_hocon(recs),
            os.path.join("terraform", "queues.auto.tfvars.json"): render_tfvars(queues)}
    rc = 0
    for rel, want in outs.items():
        try:
            p = safe_dest(root, rel)
        except OSError as e:
            sys.stderr.write("%s\n" % e)
            return 1
        have = None
        if os.path.exists(p):
            with open(p, encoding="utf-8") as f:
                have = f.read()
        if check:
            if have != want:
                sys.stderr.write("STALE: %s differs from what queues.yaml renders (run: make -C sqs gen)\n" % rel)
                rc = 1
        elif have != want:
            try:
                write_safe(root, rel, want)
            except OSError as e:
                sys.stderr.write("%s\n" % e)
                return 1
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
