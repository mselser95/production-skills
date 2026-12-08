#!/usr/bin/env python3
"""rabbitmq_defs.py - renders secrets/definitions.json from rabbitmq/definitions/definitions.json.

  python3 -I rabbitmq_defs.py render <module-root> <outdir>   write <user>_password (0600) and definitions.json (0600)
  python3 -I rabbitmq_defs.py users  <module-root>            print the user names, one per line
  python3 -I rabbitmq_defs.py fresh  <module-root> <file>     exit 0 only when <file> is the source with real hashes (nothing else differs)

The tree holds `@HASH:<user>@` placeholders only. A password is 24 random bytes (base64url) and is
written to a file, never printed; the hash is RabbitMQ's rabbit_password_hashing_sha256:
base64(salt(4) || sha256(salt || password)).
"""
import base64, hashlib, json, os, re, secrets, sys

PLACEHOLDER = re.compile(r"^@HASH:([a-z][a-z0-9_]*)@$")


def load(root):
    with open(os.path.join(root, "rabbitmq", "definitions", "definitions.json")) as fh:
        return json.load(fh)


def rabbit_sha256(password):
    salt = os.urandom(4)
    return base64.b64encode(salt + hashlib.sha256(salt + password.encode()).digest()).decode()


def write_private(path, text):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as fh:
        fh.write(text)


def main(argv):
    if len(argv) >= 3 and argv[1] == "users":
        for u in load(argv[2])["users"]:
            print(u["name"])
        return 0
    if len(argv) == 4 and argv[1] == "render":
        root, out = argv[2], argv[3]
        defs = load(root)
        os.makedirs(out, mode=0o700, exist_ok=True)
        for u in defs["users"]:
            m = PLACEHOLDER.match(u["password_hash"])
            if not m or m.group(1) != u["name"]:
                print("rabbitmq_defs: user %s has no @HASH:%s@ placeholder" % (u["name"], u["name"]), file=sys.stderr)
                return 1
            pw = secrets.token_urlsafe(24)
            write_private(os.path.join(out, u["name"] + "_password"), pw)
            u["password_hash"] = rabbit_sha256(pw)
        write_private(os.path.join(out, "definitions.json"), json.dumps(defs, indent=2) + "\n")
        return 0
    if len(argv) == 4 and argv[1] == "fresh":
        src = load(argv[2])
        with open(argv[3]) as fh:
            got = json.load(fh)
        for u in got.get("users", []):
            if PLACEHOLDER.match(u.get("password_hash", "@HASH:x@")) or not u.get("password_hash"):
                print("rabbitmq_defs: %s carries no real password hash" % argv[3], file=sys.stderr)
                return 1
            u["password_hash"] = "@HASH:%s@" % u["name"]
        if got != src:
            print("rabbitmq_defs: %s differs from definitions/definitions.json beyond the password hashes; remove it and rerun bootstrap/gen-secrets.sh" % argv[3], file=sys.stderr)
            return 1
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
