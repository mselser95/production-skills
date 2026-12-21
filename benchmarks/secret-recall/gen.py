#!/usr/bin/env python3
# provenance: candidate; ttl: 2027-06-01; pinning: true
"""gen.py SEED OUTDIR -- generate a labelled corpus of synthetic secret leaks and decoys.

Layout: OUTDIR/leak/<class>/<n>.<ext>, OUTDIR/decoy/<class>/<n>.<ext>, OUTDIR/manifest.json
(one row per file: path relative to OUTDIR, label leak|decoy, class). Every value is generated at run time from
random.Random(SEED), so the same seed gives byte-identical files; NO secret-shaped literal lives in this source (a
prefix such as the AWS id one is assembled from pieces). The corpus is never committed, only this generator.
Standard library only.
"""
import base64
import io
import json
import os
import random
import sys
import zipfile

PER_CLASS = 8
HEX = "0123456789abcdef"
ALNUM = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
KEYNAMES = ["API_SECRET", "SIGNER_PRIVATE_KEY", "HL_API_SECRET", "ROOT_SIGNER_SEED", "WALLET_KEY", "EXCHANGE_API_KEY",
            "MASTER_KEY", "VENUE_SECRET_KEY"]
HOSTS = ["db.internal.example", "cache.svc.example", "api.vendor.example", "10.0.3.7", "broker.example.org"]
USERS = ["svc", "admin", "app_rw", "deploy", "reader"]
DECOY_SHA = ["sha256", "digest", "checksum", "txid", "commit", "public_key", "merkle_root", "image_digest"]


class G:
    def __init__(self, seed):
        self.seed = seed
        self.r = random.Random(seed)

    def hex(self, n=64):
        return "".join(self.r.choice(HEX) for _ in range(n))

    def alnum(self, n):
        return "".join(self.r.choice(ALNUM) for _ in range(n))

    def pick(self, xs):
        return xs[self.r.randrange(len(xs))]

    def aws_pair(self):
        # assembled from pieces: the prefix is never a source literal
        return ("AK" + "IA" + "".join(self.r.choice("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567") for _ in range(16)),
                self.alnum(40))


def pdf(text):
    body = "BT /F1 12 Tf 72 720 Td (%s) Tj ET" % text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
    objs = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
            "<< /Length %d >>\nstream\n%s\nendstream" % (len(body), body), "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    out, offs = "%PDF-1.4\n", []
    for i, o in enumerate(objs, 1):
        offs.append(len(out))
        out += "%d 0 obj\n%s\nendobj\n" % (i, o)
    x = len(out)
    out += "xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1) + "".join("%010d 00000 n \n" % o for o in offs)
    out += "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, x)
    return out.encode("latin-1")


def _zi(name):
    """fixed member timestamp: ZipFile.writestr(str) stamps the wall clock, so two runs would differ"""
    zi = zipfile.ZipInfo(name, (2020, 1, 1, 0, 0, 0))
    zi.compress_type = zipfile.ZIP_DEFLATED
    return zi


def ooxml(member, xml_wrap, text):
    b = io.BytesIO()
    with zipfile.ZipFile(b, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr(_zi("[Content_Types].xml"), '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>')
        z.writestr(_zi(member), xml_wrap % text)
    return b.getvalue()


DOCX = '<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>%s</w:t></w:r></w:p></w:body></w:document>'
PPTX = '<?xml version="1.0"?><p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><p:cSld><p:spTree><a:p><a:r><a:t>%s</a:t></a:r></a:p></p:spTree></p:cSld></p:sld>'


def leaks(g):
    """class -> list of (extension, bytes-or-str) generators, called PER_CLASS times"""
    CONST_RUN = "".join(random.Random(g.seed + "|const").choice(HEX) for _ in range(64))  # one run, same in every file of a seed
    def url_user(i):
        u, pw, h = g.pick(USERS), g.alnum(24), g.pick(HOSTS)
        s = g.pick(["postgres", "mysql", "amqps", "https", "mongodb"])
        line = "%s://%s:%s@%s/app" % (s, u, pw, h)
        return g.pick([("env", "DATABASE_URL=%s\n" % line), ("yaml", "datasource:\n  url: %s\n" % line), ("txt", "connect to %s now\n" % line)])

    def url_nouser(i):
        pw, h = g.alnum(26), g.pick(HOSTS)
        s = g.pick(["redis", "https", "rediss", "amqp"])
        line = "%s://:%s@%s:6379/0" % (s, pw, h)
        return g.pick([("env", "REDIS_URL=%s\n" % line), ("yaml", "cache:\n  url: %s\n" % line), ("sh", "curl -s %s\n" % line)])

    def query(i):
        p = g.pick(["api_key", "access_token", "apikey", "token"])
        v = g.hex(32) if i % 2 else g.alnum(36)
        u = "https://%s/v1/data?%s=%s&limit=10" % (g.pick(HOSTS), p, v)
        return g.pick([("txt", "GET %s\n" % u), ("env", "FEED_URL=%s\n" % u), ("md", "see [feed](%s)\n" % u)])

    def hexfmt(fmt):
        def f(i):
            n, v = g.pick(KEYNAMES), g.hex()
            if fmt == "env":
                return "env", "# service config\n%s=%s\nLOG_LEVEL=info\n" % (n, v)
            if fmt == "json":
                return "json", json.dumps({"service": "feed", n.lower(): v, "retries": 3}, indent=2) + "\n"
            if fmt == "yaml":
                return "yaml", "service: feed\nsecrets:\n  %s: %s\n" % (n.lower(), v)
            if fmt == "toml":
                return "toml", '[service]\nname = "feed"\n%s = "%s"\n' % (n.lower(), v)
            if fmt == "k8s":
                return "yaml", "env:\n  - name: %s\n    value: \"%s\"\n" % (n, v)
            if fmt == "docker":
                return "sh", "docker run -d -e %s=%s -e MODE=prod registry.example/app:1.2\n" % (n, v)
            return "sh", "#!/bin/sh\nexport %s=%s\nexec ./run\n" % (n, v)
        return f

    def b64aws(i):
        k, s = g.aws_pair()
        raw = "AWS_ACCESS_KEY_ID=%s\nAWS_SECRET_ACCESS_KEY=%s\n" % (k, s)
        b = base64.b64encode(raw.encode()).decode()
        return g.pick([("yaml", "apiVersion: v1\nkind: Secret\ndata:\n  creds: %s\n" % b), ("json", json.dumps({"blob": b}) + "\n"),
                       ("txt", "token blob: %s\n" % b)])

    def doc(kind):
        def f(i):
            t = "%s=%s" % (g.pick(KEYNAMES), g.hex())
            if kind == "pdf":
                return "pdf", pdf("Runbook note: " + t)
            if kind == "docx":
                return "docx", ooxml("word/document.xml", DOCX, "Runbook note: " + t)
            return "pptx", ooxml("ppt/slides/slide1.xml", PPTX, "Runbook note: " + t)
        return f

    def unusual(i):
        name = g.pick([".env.production.local", "prod.env", "secrets.env.bak", ".envrc", "app.env.d-10-keys", "env.staging", ".env.ci", "keys.env"])
        return "NAME:" + name, "%s=%s\n" % (g.pick(KEYNAMES), g.hex())


    # ---- classes review rounds found the scanner missing at some point ----
    def crlf_env(i):
        n = g.pick(KEYNAMES)
        return "env", "# service config\r\n%s=%s\r\nLOG_LEVEL=info\r\n" % (n, g.hex())

    def crlf_yaml(i):
        n = g.pick(KEYNAMES).lower()
        return "yaml", "service: feed\r\nsecrets:\r\n  %s: %s\r\n" % (n, g.hex())

    def yaml_block(i):
        n, v = g.pick(KEYNAMES).lower(), g.hex()
        head = ["|", ">-", "|2-", "!!binary |", "&anc |", "|", "|-", ">"][i % 8]
        gap = "\n\n" if i % 8 == 5 else "\n"
        ind = "    " if i % 8 == 2 else "  "
        return "yaml", "service: feed\nsecrets:\n  %s: %s%s%s%s\n  other: 1\n" % (n, head, gap, ind, v)

    def k8s_pair(kind):
        def f(i):
            n, v = g.pick(KEYNAMES), g.hex()
            if kind == "json":
                return "yaml", 'env: [{"name": "%s", "value": "%s"}]\n' % (n, v)
            if kind == "comment":
                return "yaml", "env:\n  - name: %s\n    # rotated by ops\n    value: \"%s\"\n" % (n, v)
            return "yaml", "containers:\n- env:\n  - name: %s\n    value: %s\n" % (n, v)
        return f

    def boolword(i):
        w = g.pick(["true", "false", "null"])
        k = g.pick(["signer", "signer_key", "private_key", "SIGNER_PRIVATE_KEY"])
        return g.pick([("env", "dry_run=%s %s=%s\n" % (w, k, g.hex())), ("sh", "run --verbose=%s %s=%s ./go\n" % (w, k, g.hex()))])

    def after_const(i):
        c = CONST_RUN
        k = g.pick(["signer", "SIGNER_PRIVATE_KEY", "api_secret"])
        return g.pick([("env", "pinned=%s %s=%s\n" % (c, k, g.hex())), ("txt", "%s %s=%s\n" % (c, k, g.hex()))])

    def between_decoys(i):
        k = g.pick(["signer", "SIGNER_PRIVATE_KEY", "api_secret"])
        return "env", "digest=%s %s=%s sha256=%s\n" % (g.hex(), k, g.hex(), g.hex())

    def sha_prefix(i):
        n = g.pick(KEYNAMES)
        return g.pick([("env", "%s=sha256:%s\n" % (n, g.hex())), ("yaml", "secrets:\n  %s: sha256:%s\n" % (n.lower(), g.hex()))])

    def sk_names(i):
        n = ["sk1", "SK2", "user_Sk"][i % 3]
        return g.pick([("env", "%s=%s\n" % (n, g.hex())), ("sh", "export %s=%s\n" % (n, g.hex()))])

    def x_signer(i):
        return "sh", "curl -s -H 'X-Signer: %s' https://%s/v1/orders\n" % (g.hex(), g.pick(HOSTS))

    def hex128(i):
        v = g.hex(128)
        return g.pick([("env", "private_key=%s\n" % v), ("json", json.dumps({"private_key": v}) + "\n"),
                       ("yaml", "wallet:\n  private_key: %s\n" % v)])

    c = {"url_userinfo_user": url_user, "url_userinfo_nouser": url_nouser, "query_secret": query}
    for f in ("env", "json", "yaml", "toml", "k8s", "docker", "shell"):
        c["hex64_" + f] = hexfmt(f)
    c["b64_aws"] = b64aws
    for k in ("pdf", "docx", "pptx"):
        c["doc_" + k] = doc(k)
    c["unusual_env_name"] = unusual
    c.update({"crlf_env": crlf_env, "crlf_yaml": crlf_yaml, "yaml_block_scalar": yaml_block,
              "k8s_pair_two_line": k8s_pair("two"), "k8s_pair_json": k8s_pair("json"), "k8s_pair_comment": k8s_pair("comment"),
              "bool_word_line": boolword, "key_after_const_hex": after_const, "key_between_decoys": between_decoys,
              "sha256_prefixed_value": sha_prefix, "sk_names": sk_names, "x_signer_header": x_signer, "hex128_private_key": hex128})
    return c


def decoys(g):
    def named(i):
        n = DECOY_SHA[i % len(DECOY_SHA)]
        v = g.hex()
        return g.pick([("txt", "%s: %s\n" % (n, v)), ("json", json.dumps({n: v}) + "\n"), ("yaml", "%s: \"%s\"\n" % (n, v)),
                       ("env", "%s=%s\n" % (n.upper(), v))])

    def image(i):
        return "yaml", "image: registry.example/app/%s@sha256:%s\n" % (g.alnum(6).lower(), g.hex())

    def commit(i):
        return "txt", "commit %s\nAuthor: dev <dev@example.org>\n\n    fix typo\n" % g.hex(40)

    def txid(i):
        return "txt", "tx %s confirmed in block %d\n" % (g.hex(), g.r.randrange(10**6, 10**7))

    def lock(i):
        k = i % 4
        if k == 0:
            return "json", '{"node_modules/x": {"version": "1.%d.0", "integrity": "sha512-%s=="}}\n' % (i, base64.b64encode(bytes(g.r.randrange(256) for _ in range(64))).decode()[:86])
        if k == 1:
            return "sum", "example.org/mod v1.%d.0 h1:%s=\n" % (i, base64.b64encode(bytes(g.r.randrange(256) for _ in range(32))).decode()[:43])
        if k == 2:
            return "lock", '[[package]]\nname = "x"\nversion = "0.%d.0"\nchecksum = "%s"\n' % (i, g.hex())
        return "lock", "x@^1.%d:\n  version \"1.%d.0\"\n  resolved \"https://reg.example/x-1.%d.0.tgz#%s\"\n" % (i, i, i, g.hex(40))

    def pub(i):
        return g.pick([("json", json.dumps({"signer": "0x" + g.hex(40), "public_key": g.hex(66)}) + "\n"), ("toml", 'public_key = "%s"\n' % g.hex(64))])


    def txid_eq(i):
        return g.pick([("env", "txid=%s\n" % g.hex()), ("sh", "echo txid=%s status=ok\n" % g.hex()), ("txt", "txid=%s block=%d\n" % (g.hex(), i))])

    def pub_eq(i):
        return g.pick([("env", "public_key=%s\n" % g.hex()), ("txt", "public_key=%s\n" % g.hex(66)), ("sh", "export public_key=%s\n" % g.hex())])

    def gl_sha(i):
        return "sh", "#!/bin/sh\nset -e\ngl_sha=%s\ncurl -sLO https://%s/gl-%d.tgz\necho \"$gl_sha  gl-%d.tgz\" | sha256sum -c\n" % (g.hex(), g.pick(HOSTS), i, i)

    def image_pin(i):
        return g.pick([("Dockerfile", "FROM registry.example/base@sha256:%s\n" % g.hex()),
                       ("yaml", "services:\n  app:\n    image: registry.example/app@sha256:%s\n" % g.hex())])

    def integrity(i):
        h = base64.b64encode(bytes(g.r.randrange(256) for _ in range(64))).decode()
        return g.pick([("json", '{"integrity": "sha512-%s"}\n' % h), ("txt", "integrity sha512-%s\n" % h), ("json", '{"integrity": "sha256-%s"}\n' % base64.b64encode(bytes(g.r.randrange(256) for _ in range(32))).decode())])

    def commit_log(i):
        return "txt", "commit %s\nMerge: %s %s\nAuthor: dev <dev@example.org>\n\n    release\n" % (g.hex(40), g.hex(7), g.hex(7))

    return {"decoy_txid_eq": txid_eq, "decoy_public_key_eq": pub_eq, "decoy_gl_sha": gl_sha, "decoy_image_pin": image_pin,
            "decoy_integrity_line": integrity, "decoy_commit_log": commit_log, "decoy_digest": named, "decoy_image_digest": image, "decoy_commit": commit, "decoy_txid": txid,
            "decoy_lockfile": lock, "decoy_public_key": pub}


def main():
    if len(sys.argv) != 3:
        print("usage: gen.py SEED OUTDIR", file=sys.stderr)
        return 2
    seed, out = sys.argv[1], sys.argv[2]
    g = G(seed)
    rows = []
    for label, table in (("leak", leaks(g)), ("decoy", decoys(g))):
        for cls in sorted(table):
            d = os.path.join(out, label, cls)
            os.makedirs(d, exist_ok=True)
            for i in range(PER_CLASS):
                ext, body = table[cls](i)
                fname = "%d.%s" % (i, ext)
                if ext.startswith("NAME:"):
                    fname = "%d/%s" % (i, ext[5:])
                    os.makedirs(os.path.join(d, str(i)), exist_ok=True)
                    ext = None
                p = os.path.join(d, fname)
                with open(p, "wb") as f:
                    f.write(body if isinstance(body, bytes) else body.encode())
                rows.append({"path": os.path.relpath(p, out), "label": label, "class": cls})
    with open(os.path.join(out, "manifest.json"), "w") as f:
        json.dump({"seed": seed, "files": rows}, f, indent=1)
    print("gen: %d files (%d leak, %d decoy)" % (len(rows), sum(r["label"] == "leak" for r in rows), sum(r["label"] == "decoy" for r in rows)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
