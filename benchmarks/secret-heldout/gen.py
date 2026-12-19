#!/usr/bin/env python3
"""gen.py -- held-out secret corpus generator (stdlib only). Reads spec.json, writes at RUN TIME into --out:
     corpus/<case>/<files>   what a scanner sees (one directory per case, an opaque id, nothing else)
     labels.tsv              case, family, kind (pos|decoy), class, carriers, value-hash: the scorer reads it, a scanner never does
Values come from grammars and the seed; none is stored anywhere in the repo. HELDOUT_MUTATE=nodecoys drops every decoy, =nopem drops the private-key family (selftest mutations).
--profile / HELDOUT_PROFILE selects an opt-in profile of spec.json (secretbench-mix: the SecretBench true-secret shares, see notes/cycles/2026-12-19-secret-corpus-mix.md); none = the default corpus, byte-identical to before.
provenance: candidate (ttl 2027-06-30) -- pinning: false; the real-leak shapes follow SecretBench / Meli (see notes/cycles/2026-12-17-secret-heldout.md),
the weights are a hypothesis, no value is pinned."""
import argparse, base64, hashlib, json, os, random, sys

HERE = os.path.dirname(os.path.abspath(__file__))


def load_spec(path=None):
    with open(path or os.path.join(HERE, "spec.json")) as f:
        return json.load(f)


def seg_value(spec, rng, shape):
    out = []
    for seg in shape:
        if "lit" in seg:
            out.append("".join(seg["lit"]))
        else:
            n = seg["n"]
            n = rng.randint(n[0], n[1]) if isinstance(n, list) else n
            cs = spec["sets"][seg["set"]]
            out.append("".join(rng.choice(cs) for _ in range(n)))
    return "".join(out)


def b64u(b):
    return base64.urlsafe_b64encode(b).decode().rstrip("=")


def rnd_alnum(spec, rng, n):
    cs = spec["sets"]["alnum"]
    return "".join(rng.choice(cs) for _ in range(n))


def gen_jwt(spec, rng):
    h = b64u(json.dumps({"alg": rng.choice(["HS256", "RS256", "ES256"]), "typ": "JWT"}, separators=(",", ":")).encode())
    p = b64u(json.dumps({"sub": rnd_alnum(spec, rng, 12), "iat": rng.randint(1600000000, 1800000000), "exp": rng.randint(1800000001, 1900000000)}, separators=(",", ":")).encode())
    sig = "".join(rng.choice(spec["sets"]["b64url"]) for _ in range(43))
    return h + "." + p + "." + sig


def gen_dburl(spec, rng, cls):
    scheme = rng.choice(cls["scheme"])
    user = rnd_alnum(spec, rng, rng.randint(5, 9)).lower()
    pw = "".join(rng.choice(spec["sets"]["alnum"]) for _ in range(rng.randint(12, 24)))
    host = rnd_alnum(spec, rng, 8).lower() + rng.choice([".internal", ".corp.net", ".rds.cloud", ".svc"])
    port = rng.choice(["5432", "27017", "3306", "6379", "5672"])
    return "%s://%s:%s@%s:%s/%s" % (scheme, user, pw, host, port, rnd_alnum(spec, rng, 6).lower())


def gen_pwphrase(spec, rng):
    w = spec["words"]
    return "%s-%s%d%s" % (rng.choice(w).capitalize(), rng.choice(w), rng.randint(10, 99), rng.choice("!#%"))


def gen_value(spec, rng, cls):
    g = cls.get("gen")
    if g == "jwt":
        return gen_jwt(spec, rng)
    if g == "dburl":
        return gen_dburl(spec, rng, cls)
    if g == "pwphrase":
        return gen_pwphrase(spec, rng)
    return seg_value(spec, rng, cls["shape"])


def pem_body(rng, pt):
    der = bytes(pt["pre"]) + bytes(rng.getrandbits(8) for _ in range(pt["der"] - len(pt["pre"]) + rng.randint(-8, 8)))
    b = base64.b64encode(der).decode()
    return "\n".join(b[i:i + 64] for i in range(0, len(b), 64))


def gen_pem(spec, rng, pt):
    label = "".join(pt["label"])
    body = pem_body(rng, pt)
    if pt.get("armor"):
        crc = "=" + "".join(rng.choice(spec["sets"]["b64"][:-2]) for _ in range(4))
        body = "Version: Test 1.0\n\n" + body + "\n" + crc
    return "-----BEGIN %s-----\n%s\n-----END %s-----\n" % (label, body, label)


def decoy_pem(spec, rng, kind):
    if kind == "pubkey":
        pt = {"pre": [48, 130], "der": 294}
        label = "PUBLIC KEY"
    elif kind == "cert":
        pt = {"pre": [48, 130], "der": 800}
        label = "CERTIFICATE"
    else:
        label = "".join(rng.choice(spec["pem_types"])["label"])
        body = "REDACTED" if kind == "redacted" else "...\n" + rng.choice(spec["placeholders"]) + "\n..."
        return "-----BEGIN %s-----\n%s\n-----END %s-----\n" % (label, body, label)
    return "-----BEGIN %s-----\n%s\n-----END %s-----\n" % (label, pem_body(rng, pt), label)


def decoy_value(spec, rng, family, kind, cls):
    """a non-secret that is the same SHAPE FAMILY as a positive of `family`."""
    S = spec["sets"]
    if kind == "uuid":
        h = "".join(rng.choice(S["hex"]) for _ in range(32))
        return "%s-%s-4%s-a%s-%s" % (h[:8], h[8:12], h[13:16], h[17:20], h[20:])
    if kind == "hash":
        return "".join(rng.choice(S["hex"]) for _ in range(rng.choice([32, 40, 64])))
    if kind == "highent":
        return "".join(rng.choice(S["b64"]) for _ in range(rng.choice([44, 64, 88])))
    if kind == "placeholder":
        return rng.choice(spec["placeholders"])
    if kind == "example":
        # a positive's own prefix grammar, tail replaced by the documentation filler
        pre = "".join(cls["shape"][0].get("lit", [""])) if cls and "shape" in cls else ""
        return pre + "EXAMPLE" + "X" * rng.randint(6, 14)
    if kind == "doc-bearer":
        return "Bearer <" + rng.choice(["token", "your-token", "access_token"]) + ">"
    if kind == "placeholder-creds":
        return "%s://%s:%s@localhost:5432/%s" % (rng.choice(["postgres", "mysql", "mongodb", "redis"]), rng.choice(["user", "admin", "root"]), rng.choice(["password", "changeme", "secret", "pass"]), rng.choice(["db", "app", "test"]))
    if kind == "no-creds":
        return "%s://%s.internal:%s/%s" % (rng.choice(["postgres", "mysql", "mongodb", "redis"]), rnd_alnum(spec, rng, 8).lower(), rng.choice(["5432", "27017"]), rnd_alnum(spec, rng, 5).lower())
    if kind == "server-url":
        # a credential-free server / endpoint URL (SecretBench: 9,970 Database and Server URL candidates, 162 true)
        return rng.choice(["https://%s.internal:8443/", "http://%s.svc:8080/health", "jdbc:postgresql://%s.corp.net:5432/app", "amqp://%s.rds.cloud:5672/"]) % rnd_alnum(spec, rng, 8).lower()
    if kind == "templated":
        return "%s://${DB_USER}:${DB_PASS}@${DB_HOST}:5432/app" % rng.choice(["postgres", "mysql"])
    if kind == "masked":
        return rng.choice(["********", "****", "<hidden>", "[redacted]", ""])
    if kind == "envref":
        return rng.choice(["${DB_PASSWORD}", "$PASSWORD", "{{ password }}", "%(password)s", "env:PASSWORD"])
    if kind == "bcrypt":
        return "$2b$12$" + "".join(rng.choice(S["b64"][:-2] + "./") for _ in range(53))
    raise ValueError(kind)


def q(v):
    return json.dumps(v)


def render(carrier, name, value, rng, filler):
    """-> (filename, text). Multi-line values follow each format's own rules."""
    ml = "\n" in value
    fl = rng.sample(filler, 3)
    if carrier == "pem":
        return "key.pem", value
    if carrier == "env":
        return ".env", "# deploy\nLOG_LEVEL=info\n%s=%s\nPORT=8080\n" % (name.upper(), q(value) if ml else value)
    if carrier == "toml":
        v = "'''\n" + value + "'''" if ml else q(value)
        return "config.toml", "[service]\n%s\n%s\n[secrets]\n%s = %s\n%s\n" % (fl[0], fl[1], name, v, fl[2])
    if carrier == "yaml":
        if ml:
            v = "|\n" + "".join("    " + ln + "\n" for ln in value.splitlines())
            return "values.yaml", "service:\n  replicas: 2\n  %s: %s" % (name, v)
        return "values.yaml", "service:\n  replicas: 2\n  %s: %s\n  tier: web\n" % (name, q(value))
    if carrier == "json":
        return "settings.json", json.dumps({"service": "api", "retries": 3, name: value}, indent=2) + "\n"
    if carrier == "txt":
        if ml:
            return "notes.txt", "deploy notes\n%s:\n%s\nremember to rotate\n" % (name, value)
        return "notes.txt", "deploy notes\n%s: %s\nremember to rotate\n" % (name, value)
    if carrier == "js":
        return "app.js", "const cfg = {\n  region: 'eu',\n  %s: %s,\n};\nmodule.exports = cfg;\n" % (name, q(value))
    if carrier == "html":
        return "index.html", ("<html><head><title>app</title></head><body>\n<script>\n  var config = { %s: %s, debug: false };\n"
                              "  init(config);\n</script>\n</body></html>\n") % (name, q(value))
    raise ValueError(carrier)


def alloc(total, weights):
    """largest-remainder apportionment, deterministic."""
    raw = {k: total * w for k, w in weights.items()}
    out = {k: int(v) for k, v in raw.items()}
    left = total - sum(out.values())
    for k in sorted(raw, key=lambda k: (-(raw[k] - out[k]), k))[:left]:
        out[k] += 1
    return out


def apply_profile(spec, name):
    """-> a spec copy with the named opt-in profile laid over it (spec["profiles"][name]); None / '' = the default profile, untouched."""
    if not name:
        return spec
    prof = spec["profiles"][name]
    s = dict(spec)
    s["families"] = prof["families"]
    s["decoy_ratio"] = prof["decoy_ratio"]
    s["decoy_kinds"] = dict(spec["decoy_kinds"], **prof.get("decoy_kinds", {}))
    if "pem_types" in prof:
        s["pem_types"] = [p for p in spec["pem_types"] if p["id"] in prof["pem_types"]]
    return s


def generate(spec, seed, n_pos, out, mutate=None, profile=None):
    spec = apply_profile(spec, profile)
    rng = random.Random(seed)
    mutate = mutate if mutate is not None else os.environ.get("HELDOUT_MUTATE", "")
    fams = spec["families"]
    if mutate == "nopem":
        fams = {k: v for k, v in fams.items() if k != "pem"}
    wsum = sum(f["weight"] for f in fams.values())
    counts = alloc(n_pos, {k: f["weight"] / wsum for k, f in fams.items()})
    corpus = os.path.join(out, "corpus")
    os.makedirs(corpus, exist_ok=True)
    byfam = {}
    for c in spec["classes"]:
        byfam.setdefault(c["family"], []).append(c)
    rows, cases = [], []
    for fam in sorted(fams):
        for i in range(counts[fam]):
            cases.append((fam, "pos"))
        if mutate != "nodecoys":
            for i in range(round(counts[fam] * (spec["decoy_ratio"][fam] if isinstance(spec["decoy_ratio"], dict) else spec["decoy_ratio"]))):
                cases.append((fam, "decoy"))
    rng.shuffle(cases)
    ids = list(range(len(cases)))
    rng.shuffle(ids)
    for cid, (fam, kind) in zip(ids, cases):
        case = "c%05d" % cid
        d = os.path.join(corpus, case)
        os.makedirs(d)
        carriers = fams[fam]["carriers"]
        if fam == "pem":
            pts = spec["pem_types"]
            if kind == "pos":
                pt = rng.choice(pts)
                clsid, value, name = pt["id"], gen_pem(spec, rng, pt), rng.choice(["private_key", "ssh_key", "tls_key", "key", "deploy_key", "PRIVATE_KEY"])
            else:
                dk = rng.choice(spec["decoy_kinds"][fam])
                clsid, value, name = "pem-decoy-" + dk, decoy_pem(spec, rng, dk), rng.choice(["public_key", "ca_cert", "key", "tls_cert", "deploy_key"])
        else:
            cls = rng.choice(byfam[fam])
            if kind == "pos":
                clsid, value, name = cls["id"], gen_value(spec, rng, cls), rng.choice(cls["names"])
            else:
                dk = rng.choice(spec["decoy_kinds"][fam])
                if dk == "example" and "shape" not in cls:
                    dk = "placeholder"
                # decoys sit under the same key names as positives AND under neutral ones
                # (a hash under a secret-looking key would be indistinguishable from a positive: those sit under neutral names only)
                name = rng.choice(spec["decoy_names"] if dk in ("hash", "uuid", "highent") else cls["names"])
                clsid, value = "decoy-" + dk, decoy_value(spec, rng, fam, dk, cls)
        nfiles = 3 if (kind == "pos" and rng.random() < spec["repeat_share"]) else 1
        used = rng.sample(carriers, nfiles) if nfiles > 1 else [rng.choice(carriers)]
        for car in used:
            fname, text = render(car, name, value, rng, spec["filler"])
            with open(os.path.join(d, fname), "w") as f:
                f.write(text)
        rows.append((case, fam, kind, clsid, "+".join(used), hashlib.sha256(value.encode()).hexdigest()[:8]))
    rows.sort()
    with open(os.path.join(out, "labels.tsv"), "w") as f:
        for r in rows:
            f.write("\t".join(r) + "\n")
    return rows


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--out", required=True)
    ap.add_argument("--seed", type=int)
    ap.add_argument("--n", type=int)
    ap.add_argument("--spec")
    ap.add_argument("--profile", help="opt-in corpus profile of spec.json (e.g. secretbench-mix); default: HELDOUT_PROFILE or the default profile")
    a = ap.parse_args(argv)
    spec = load_spec(a.spec)
    seed = a.seed if a.seed is not None else spec["default_seed"]
    n = a.n if a.n is not None else spec["default_n_positive"]
    profile = a.profile if a.profile is not None else os.environ.get("HELDOUT_PROFILE", "")
    rows = generate(spec, seed, n, a.out, profile=profile)
    print("seed=%d cases=%d" % (seed, len(rows)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
