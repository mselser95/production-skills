#!/usr/bin/env python3
"""Generate and gate the NATS auth config. No hand-written grammar is ever parsed.

nats/auth.json is the source of truth (real JSON parser, duplicate keys refused, strict
schema, character allowlists). The server reads secrets/auth.conf, rendered from it in ONE
canonical form (every string double-quoted, one key per line, fixed order, no comments), and the
committed secrets/auth.example.conf must be BYTE-IDENTICAL to that render. conf/server.conf is
hand-written but every non-comment line must match one exact canonical line, in order.

  nats-gen-conf.py check <root>                 RED lines, exit 1 on any
  nats-gen-conf.py auth <root> [--hashes F.json]  print the canonical auth.conf (F maps user -> bcrypt)
  nats-gen-conf.py users <root>                 print account:user lines (after validation)
"""
import glob, json, os, re, sys

errs = []
def red(rule, why): errs.append("RED %s: %s" % (rule, why))
def load_json(path):
    def hook(pairs):
        d = {}
        for k, v in pairs:
            if k in d: raise ValueError("duplicate key %r" % k)
            d[k] = v
        return d
    return json.load(open(path), object_pairs_hook=hook)

NAME = re.compile(r"[A-Za-z0-9_-]+")
SUBJ = re.compile(r"[A-Za-z0-9_-]+(\.([A-Za-z0-9_-]+|\*))*(\.>)?")
BCRYPT = re.compile(r"\$2[aby]\$\d\d\$[./A-Za-z0-9]{53}")

def validate(data, root):
    n = root + "/nats"
    streams = {}
    for p in glob.glob(n + "/streams/*.json"):
        try: c = load_json(p); streams[c["name"]] = c.get("subjects", [])
        except Exception as e: red("auth", "%s: %s" % (os.path.basename(p), e))
    pairs = {tuple(os.path.basename(p)[:-5].partition(".")[::2]) for p in glob.glob(n + "/consumers/*.json")}
    pats = [x for v in streams.values() for x in v]
    def covered(item):
        it = item.split(".")
        for pat in pats:
            pt = pat.split("."); ok = True
            for i, t in enumerate(it):
                if i >= len(pt): ok = False; break
                if pt[i] == ">": break
                if t in ("*", ">") or (t != pt[i] and pt[i] != "*"): ok = False; break
            else: ok = len(it) == len(pt)
            if ok: return True
        return False
    def keys(d, allowed, where):
        if not isinstance(d, dict): red("auth", "%s must be an object" % where); return False
        bad = [k for k in d if k not in allowed]
        if bad: red("auth", "%s: unknown key(s) %s" % (where, bad)); return False
        return True
    users = []
    if not keys(data, {"_comment", "accounts"}, "auth.json") or not isinstance(data.get("accounts"), list): red("auth", "auth.json needs an accounts array"); return users
    names = []
    for ac in data["accounts"]:
        if not keys(ac, {"name", "jetstream", "users"}, "an account"): continue
        an = ac.get("name")
        if not isinstance(an, str) or not NAME.fullmatch(an): red("auth", "bad account name %r" % (an,)); continue
        names.append(an)
        if an == "APP" and ac.get("jetstream") is not True: red("auth", "APP must have jetstream: true")
        if an != "APP" and "jetstream" in ac: red("auth", "only APP may enable jetstream")
        ul = ac.get("users")
        if not isinstance(ul, list) or not ul: red("auth", "account %s needs users" % an); continue
        for u in ul:
            if not keys(u, {"user", "password", "publish", "consumers"}, "a user in " + an): continue
            nm, pw = u.get("user"), u.get("password")
            if not isinstance(nm, str) or not NAME.fullmatch(nm): red("auth", "bad user name %r" % (nm,)); continue
            if any(x[1] == nm for x in users): red("auth", "user %s defined twice" % nm)
            users.append((an, nm))
            if not isinstance(pw, str) or not BCRYPT.fullmatch(pw): red("secrets", "user %s: password is not a bcrypt hash" % nm)
            if (an, nm) in (("APP", "admin"), ("SYS", "sys")):
                if "publish" in u or "consumers" in u: red("auth", "user %s: no publish/consumers expected" % nm)
                continue
            if an == "SYS": red("auth", "SYS may only contain the user sys (found %s)" % nm); continue
            pub = u.get("publish")
            if not isinstance(pub, list) or not pub: red("auth", "user %s has no publish list (it could administer streams and forge advisories)" % nm); pub = []
            for it in pub:
                if not isinstance(it, str) or not SUBJ.fullmatch(it) or it in (">", "*") or not covered(it):
                    red("auth", "user %s: publish subject %r is not allowed (must be under a stream's declared subjects; no $-subjects, no bare wildcards)" % (nm, it))
            cons = u.get("consumers", [])
            if not isinstance(cons, list): red("auth", "user %s: consumers must be a list" % nm); cons = []
            for pr in cons:
                if not (isinstance(pr, list) and len(pr) == 2 and tuple(pr) in pairs and pr[0] in streams): red("auth", "user %s: unknown consumer %r (must be [stream, consumer] present in consumers/)" % (nm, pr))
    if len(set(names)) != len(names): red("auth", "duplicate account names")
    if ("APP", "admin") not in users: red("auth", "no admin user in APP for apply-streams.sh")
    if ("SYS", "sys") not in users: red("auth", "no sys user in SYS")
    return users

def q(s):
    assert re.fullmatch(r"[A-Za-z0-9_.>*$/+-]*", s), s
    return '"%s"' % s

def render(data, hashes=None):
    hashes = hashes or {}
    o = ["accounts {"]
    for ac in data["accounts"]:
        o.append("  %s {" % ac["name"])
        if ac.get("jetstream"): o.append("    jetstream: enabled")
        o.append("    users: [")
        for u in ac["users"]:
            o += ["      {", "        user: " + q(u["user"]), "        password: " + q(hashes.get(u["user"], u["password"]))]
            if "publish" in u:
                allow = list(u["publish"])
                for s, c in u.get("consumers", []):
                    allow += ["$JS.API.CONSUMER.MSG.NEXT.%s.%s" % (s, c), "$JS.API.CONSUMER.INFO.%s.%s" % (s, c), "$JS.ACK.%s.%s.>" % (s, c)]
                o += ["        permissions: {", "          publish: {", "            allow: ["] + ["              " + q(a) for a in allow]
                o += ["            ]", "          }", "          subscribe: {", "            allow: [", '              "_INBOX.>"', "            ]", "          }", "        }"]
            o.append("      }")
        o += ["    ]", "  }"]
    o.append("}")
    return "\n".join(o) + "\n"

CONF = [r"server_name: nats-dev", r"listen: 0\.0\.0\.0:4222", r"http: 127\.0\.0\.1:8222", r"include \./auth\.conf", r"system_account: SYS",
        r"max_payload: [1-9][0-9]*(KB|MB)", r"max_control_line: [1-9][0-9]*KB", r"max_connections: [1-9][0-9]*", r"write_deadline: [1-9][0-9]*s",
        r"ping_interval: [1-9][0-9]*s", r"ping_max: [1-9][0-9]*", r"jetstream \{", r"  store_dir: /data/jetstream", r"  sync_interval: always",
        r"  max_memory_store: [1-9][0-9]*(MB|GB)", r"  max_file_store: [1-9][0-9]*(MB|GB)", r"\}"]

def check_conf(root):
    # numeric limits are [1-9]...: 0 means UNLIMITED to the server (max_connections: 0 reads back as -1)
    raw = open(root + "/nats/conf/server.conf", newline="").read()  # newline="": keep a CR visible
    if re.search(r"[\r\x00-\x08\x0b-\x1f]", raw):
        red("conf", "server.conf contains a carriage return or control character (the server may read it as a line break)")
        return
    lines = [(i + 1, l) for i, l in enumerate(open(root + "/nats/conf/server.conf").read().split("\n")) if l.strip() and not re.fullmatch(r"[ ]*#.*", l)]
    for k, (no, l) in enumerate(lines):
        if k >= len(CONF) or not re.fullmatch(CONF[k], l):
            red("conf", "server.conf line %d is not the canonical line %d (%s): %r" % (no, k + 1, CONF[k] if k < len(CONF) else "end of file", l)); return
    if len(lines) != len(CONF): red("conf", "server.conf has %d config lines, canonical form has %d" % (len(lines), len(CONF)))

def main():
    mode, root = sys.argv[1], os.path.abspath(sys.argv[2])
    try: data = load_json(root + "/nats/auth.json")
    except Exception as e: print("RED auth: auth.json: %s" % e); sys.exit(1)
    users = validate(data, root)
    if mode == "fresh":  # is this rendered auth.conf the render of auth.json, hashes aside?
        if errs:
            print("\n".join(errs)); sys.exit(1)
        h = re.compile(r'password: "\$2[aby]\$\d\d\$[./A-Za-z0-9]{53}"')
        got = open(sys.argv[3]).read(); want = render(data)
        if h.sub("P", got) != h.sub("P", want) or len(h.findall(got)) != len(h.findall(want)):
            print("RED auth: %s is STALE or hand-edited: it is not the render of auth.json (delete it and re-run bootstrap/gen-auth.sh)" % sys.argv[3]); sys.exit(1)
        return
    if mode == "auth":
        hashes = load_json(sys.argv[4]) if len(sys.argv) > 4 else None
        if errs: print("\n".join(errs), file=sys.stderr); sys.exit(1)
        sys.stdout.write(render(data, hashes)); return
    if mode == "users":
        if errs: print("\n".join(errs), file=sys.stderr); sys.exit(1)
        print("\n".join("%s:%s" % x for x in users)); return
    if not errs:
        try:
            if open(root + "/nats/secrets/auth.example.conf").read() != render(data):
                red("auth", "secrets/auth.example.conf is not byte-identical to the render of auth.json (regenerate: python3 scripts/nats-gen-conf.py auth . > nats/secrets/auth.example.conf)")
        except FileNotFoundError: red("auth", "secrets/auth.example.conf missing")
    check_conf(root)
    print("\n".join(errs)); sys.exit(1 if errs else 0)
main()
