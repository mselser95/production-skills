#!/usr/bin/env python3
"""pin-drift.py -- MANUAL drift report for everything this repo pins. A report, not a gate.

Pins read from the tree (text files; tests/, fixtures/, benchmarks/ and .git are skipped):
  * container images pinned by digest: any `repo[:tag]@sha256:<64 hex>` in image.lock files, Dockerfiles,
    compose files, workflow `image:` lines, docs; plus split lock groups (`x.image` + `x.tag` + `x.digest`);
  * GitHub actions pinned by commit: `uses: owner/repo[/path]@<40 hex> # vX.Y.Z`.
For each distinct pin it prints the pinned tag/version, the digest/SHA pinned, what the SAME tag resolves to
today, and the newest release on the same major line, then a class:
  current      same tag, same digest, nothing newer on the line
  tag-moved    same tag now resolves elsewhere (a rebuilt image: security patches; or a floating action tag)
  newer-minor  a higher minor exists on the same major (same tag shape / variant)
  newer-patch  a higher patch exists on the same major.minor
  unknown      could not resolve (rate limit, timeout, auth, no tag, unparseable lock line, request cap).
               NEVER treated as current: the reason is printed.
tag-moved wins over newer-*: the digest drift is the security signal; `newest` still shows the newer release.

It never edits a pin. Never run it in CI or on a schedule: it talks to the network (registry metadata over
HTTPS via the anonymous OCI distribution API; GitHub via `gh api`). No image is pulled.
Exit: 0 always (it is a report), 2 on a usage error.

  python3 scripts/pin-drift.py [--root DIR] [--json] [--timeout S] [--max-requests N] [--max-tag-pages N]
                               [--registry-map HOST=URL ...]
--registry-map redirects a registry host (docker.io, ghcr.io, ...) to another base URL: the selftest's fake registry.
"""
import argparse, json, os, re, subprocess, sys, urllib.error, urllib.parse, urllib.request

SKIP_DIRS = {".git", ".wt", "node_modules", "tests", "fixtures", "benchmarks", "__pycache__", ".prod"}
MAX_FILE = 2_000_000
IMG_RE = re.compile(r"(?<![A-Za-z0-9._:/$@{-])([A-Za-z0-9][A-Za-z0-9._/-]*)(?::([A-Za-z0-9][A-Za-z0-9._-]*))?@(sha256:[0-9a-f]{64})")
USES_RE = re.compile(r"uses:\s*['\"]?([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_./-]+)?)@([0-9a-f]{40})['\"]?(?:[ \t]*#[ \t]*(.*))?")
KV_RE = re.compile(r"^\s*([A-Za-z_][A-Za-z0-9_.\-/]*)\s*=\s*(.*?)\s*$")
VER_RE = re.compile(r"^(v?)(\d+(?:\.\d+)*)(.*)$")
ACCEPT = ", ".join(["application/vnd.oci.image.index.v1+json", "application/vnd.docker.distribution.manifest.list.v2+json",
                    "application/vnd.oci.image.manifest.v1+json", "application/vnd.docker.distribution.manifest.v2+json"])


class Unknown(Exception):
    pass


class Budget:
    def __init__(self, cap):
        self.cap, self.used = cap, 0

    def spend(self):
        if self.used >= self.cap:
            raise Unknown("request cap reached (%d)" % self.cap)
        self.used += 1


def parse_ver(tag):
    m = VER_RE.match(tag or "")
    if not m:
        return None
    return m.group(1), tuple(int(x) for x in m.group(2).split(".")), m.group(3)


def classify_newest(pinned_tag, tags):
    """Newest tag of the same shape (prefix, component count, variant suffix) on the pinned major: (tag, kind) or (None, None)."""
    pv = parse_ver(pinned_tag)
    if not pv or len(pv[1]) < 2:
        return None, None
    best, kind = None, None
    for t in tags:
        v = parse_ver(t)
        if not v or v[0] != pv[0] or v[2] != pv[2] or len(v[1]) != len(pv[1]) or v[1][0] != pv[1][0] or v[1] <= pv[1]:
            continue
        if best is None or v[1] > parse_ver(best)[1]:
            best = t
    if best:
        kind = "newer-minor" if parse_ver(best)[1][1] != pv[1][1] else "newer-patch"
    return best, kind


# ---------------------------------------------------------------- scanning
def walk(root):
    for dp, dns, fns in os.walk(root):
        dns[:] = sorted(d for d in dns if d not in SKIP_DIRS)
        for fn in sorted(fns):
            p = os.path.join(dp, fn)
            try:
                if os.path.islink(p) or os.path.getsize(p) > MAX_FILE:
                    continue
                with open(p, "rb") as fh:
                    raw = fh.read()
            except OSError:
                continue
            if b"\0" in raw:
                continue
            yield os.path.relpath(p, root), raw.decode("utf-8", "replace")


def scan(root):
    images, actions, bad = {}, {}, []
    for rel, text in walk(root):
        lines = text.splitlines()
        is_lock = os.path.basename(rel) == "image.lock"
        groups = {}
        for n, line in enumerate(lines, 1):
            src = "%s:%d" % (rel, n)
            for m in IMG_RE.finditer(line):
                repo, tag, dig = m.group(1), m.group(2), m.group(3)
                if len(set(dig[7:])) == 1:
                    continue  # sha256:aaaa... placeholder, not a pin
                tail = line[m.end():]
                cm = re.match(r"\s*#\s*v?(\d[\w.\-]*)", tail)
                images.setdefault((repo, tag, dig), {"srcs": [], "hint": None})["srcs"].append(src)
                if cm and not tag:
                    images[(repo, tag, dig)]["hint"] = cm.group(1)
            for m in USES_RE.finditer(line):
                com = (m.group(3) or "").strip()
                vm = next((w for w in re.split(r"[\s,;()]+", com) if re.match(r"^v?\d+(\.\d+)*$", w)), None)
                actions.setdefault((m.group(1), m.group(2), vm), []).append(src)
            if is_lock:
                s = line.strip()
                if not s or s.startswith("#"):
                    continue
                kv = KV_RE.match(line)
                if not kv:
                    bad.append((src, s))
                    continue
                k, v = kv.group(1), kv.group(2)
                if "." in k:
                    pre, _, suf = k.rpartition(".")
                    groups.setdefault(pre, {"line": n})[suf] = v
        for pre, g in groups.items():
            img, dig = g.get("image"), g.get("digest")
            if img and dig and dig.startswith("sha256:") and "@" not in img and len(dig) == 71:
                tag = g.get("tag") or None
                e = images.setdefault((img, tag, dig), {"srcs": [], "hint": None})
                e["srcs"].append("%s:%d" % (rel, g["line"]))
                if not tag and g.get("version"):
                    e["hint"] = g["version"]
    return images, actions, bad


# ---------------------------------------------------------------- registries
class Registry:
    def __init__(self, timeout, budget, rmap, pages):
        self.timeout, self.budget, self.rmap, self.pages = timeout, budget, rmap, pages
        self.tokens, self.digests, self.taglists = {}, {}, {}

    @staticmethod
    def split(repo):
        parts = repo.split("/")
        if len(parts) > 1 and ("." in parts[0] or ":" in parts[0] or parts[0] == "localhost"):
            return parts[0], "/".join(parts[1:])
        if parts[0] in ("docker.io", "index.docker.io"):
            return "docker.io", "/".join(parts[1:])
        return "docker.io", repo if "/" in repo else "library/" + repo

    def base(self, host):
        if host in self.rmap:
            return self.rmap[host]
        return "https://registry-1.docker.io" if host == "docker.io" else "https://" + host

    def req(self, method, url, headers, host, repo):
        self.budget.spend()
        h = dict(headers)
        tok = self.tokens.get((host, repo))
        if tok:
            h["Authorization"] = "Bearer " + tok
        try:
            return urllib.request.urlopen(urllib.request.Request(url, method=method, headers=h), timeout=self.timeout)
        except urllib.error.HTTPError as e:
            if e.code == 401 and not tok:
                ch = e.headers.get("Www-Authenticate", "")
                kv = dict(re.findall(r'(\w+)="([^"]*)"', ch))
                if "realm" in kv:
                    q = {k: kv[k] for k in ("service",) if k in kv}
                    q["scope"] = kv.get("scope") or "repository:%s:pull" % repo
                    self.budget.spend()
                    try:
                        with urllib.request.urlopen(kv["realm"] + "?" + urllib.parse.urlencode(q), timeout=self.timeout) as r:
                            d = json.load(r)
                    except urllib.error.HTTPError as e2:
                        raise self.fail(e2)
                    self.tokens[(host, repo)] = d.get("token") or d.get("access_token") or ""
                    return self.req(method, url, headers, host, repo)
            raise self.fail(e)

    @staticmethod
    def fail(e):
        if isinstance(e, urllib.error.HTTPError):
            if e.code == 429:
                return Unknown("rate-limited (HTTP 429)")
            if e.code in (401, 403):
                return Unknown("auth refused (HTTP %d, anonymous access not allowed)" % e.code)
            return Unknown("HTTP %d" % e.code)
        return Unknown(str(e))

    def guard(self, fn):
        try:
            return fn()
        except Unknown:
            raise
        except (TimeoutError, OSError) as e:  # urllib wraps socket timeouts in URLError(OSError)
            r = getattr(e, "reason", e)
            if "timed out" in str(r):
                raise Unknown("timeout after %ss" % self.timeout)
            raise Unknown("network error: %s" % r)
        except (ValueError, json.JSONDecodeError) as e:
            raise Unknown("bad response: %s" % e)

    def digest(self, repo, tag):
        host, name = self.split(repo)
        key = (host, name, tag)
        if key not in self.digests:
            def go():
                with self.req("HEAD", "%s/v2/%s/manifests/%s" % (self.base(host), name, urllib.parse.quote(tag)), {"Accept": ACCEPT}, host, name) as r:
                    d = r.headers.get("Docker-Content-Digest")
                    if not d:
                        raise Unknown("registry sent no Docker-Content-Digest")
                    return d
            try:
                self.digests[key] = ("ok", self.guard(go))
            except Unknown as e:
                self.digests[key] = ("err", str(e))
        st, v = self.digests[key]
        if st == "err":
            raise Unknown(v)
        return v

    def tags(self, repo):
        host, name = self.split(repo)
        key = (host, name)
        if key not in self.taglists:
            def go():
                out, url, n = [], "%s/v2/%s/tags/list?n=1000" % (self.base(host), name), 0
                trunc = False
                while url:
                    if n >= self.pages:
                        trunc = True
                        break
                    n += 1
                    with self.req("GET", url, {}, host, name) as r:
                        out += json.load(r).get("tags") or []
                        lk = r.headers.get("Link", "")
                        m = re.search(r"<([^>]+)>\s*;\s*rel=\"?next\"?", lk)
                        url = urllib.parse.urljoin(url, m.group(1)) if m else None
                        if url and host in self.rmap:
                            url = self.rmap[host] + urllib.parse.urlparse(url)._replace(scheme="", netloc="").geturl()
                return out, trunc
            try:
                self.taglists[key] = ("ok", self.guard(go))
            except Unknown as e:
                self.taglists[key] = ("err", str(e))
        st, v = self.taglists[key]
        if st == "err":
            raise Unknown(v)
        return v


class GitHub:
    def __init__(self, timeout, budget):
        self.timeout, self.budget, self.cache = timeout, budget, {}

    def api(self, path):
        if path in self.cache:
            st, v = self.cache[path]
            if st == "err":
                raise Unknown(v)
            return v
        try:
            self.budget.spend()
            try:
                p = subprocess.run(["gh", "api", path], capture_output=True, text=True, timeout=self.timeout)
            except subprocess.TimeoutExpired:
                raise Unknown("timeout after %ss (gh api)" % self.timeout)
            except FileNotFoundError:
                raise Unknown("gh not installed")
            if p.returncode != 0:
                e = (p.stderr or p.stdout).strip().replace("\n", " ")[:120]
                if re.search(r"rate limit|429|secondary", e, re.I):
                    raise Unknown("rate-limited (%s)" % e)
                raise Unknown("gh api failed: %s" % e)
            try:
                v = json.loads(p.stdout)
            except json.JSONDecodeError:
                raise Unknown("gh api returned non-JSON")
        except Unknown as e:
            self.cache[path] = ("err", str(e))
            raise
        self.cache[path] = ("ok", v)
        return v

    def tag_sha(self, repo, tag):
        o = self.api("repos/%s/git/ref/tags/%s" % (repo, tag)).get("object") or {}
        if o.get("type") == "tag":
            o = self.api("repos/%s/git/tags/%s" % (repo, o["sha"])).get("object") or {}
        if not o.get("sha"):
            raise Unknown("tag %s has no commit" % tag)
        return o["sha"]

    def tags(self, repo):
        out = []
        for page in (1, 2, 3):
            part = self.api("repos/%s/tags?per_page=100&page=%d" % (repo, page))
            out += [t.get("name", "") for t in part if isinstance(t, dict)]
            if len(part) < 100:
                break
        return out


# ---------------------------------------------------------------- report
def row(kind, name, tag, pinned, today, newest, cls, note, srcs):
    return {"class": cls, "kind": kind, "name": name, "tag": tag, "pinned": pinned, "today": today,
            "newest": newest, "note": note, "sources": srcs}


def report_images(images, reg):
    rows = []
    for (repo, tag, dig), info in sorted(images.items(), key=lambda kv: (kv[0][0], kv[0][1] or "", kv[0][2])):
        use = tag or info["hint"]
        note = "" if tag else ("tag from comment/lock version " + use if use else "")
        try:
            if not use:
                raise Unknown("no tag recorded next to the digest")
            today = reg.digest(repo, use)
            tl, trunc = reg.tags(repo)
            newest, nk = classify_newest(use, tl)
            if trunc:
                note = (note + "; " if note else "") + "tag list truncated at page cap"
            cls = "tag-moved" if today != dig else (nk or "current")
            rows.append(row("image", repo, use, dig, today, newest, cls, note, info["srcs"]))
        except Unknown as e:
            rows.append(row("image", repo, use, dig, None, None, "unknown", str(e), info["srcs"]))
    return rows


def report_actions(actions, gh):
    rows = []
    for (repo, sha, ver), srcs in sorted(actions.items(), key=lambda kv: (kv[0][0], kv[0][2] or "", kv[0][1])):
        slug = "/".join(repo.split("/")[:2])
        try:
            if not ver:
                raise Unknown("no version in the trailing comment")
            today = gh.tag_sha(slug, ver)
            newest, nk = classify_newest(ver, gh.tags(slug))
            cls = "tag-moved" if today != sha else (nk or "current")
            note = "floating major tag" if cls == "tag-moved" and len(parse_ver(ver)[1]) == 1 else ""
            rows.append(row("action", repo, ver, sha, today, newest, cls, note, srcs))
        except Unknown as e:
            rows.append(row("action", repo, ver, sha, None, None, "unknown", str(e), srcs))
    return rows


def short(d):
    return "-" if not d else d.replace("sha256:", "")[:12]


def table(rows):
    hdr = ("CLASS", "KIND", "NAME", "TAG", "PINNED", "TODAY", "NEWEST", "SOURCE", "NOTE")
    data = [hdr] + [(r["class"], r["kind"], r["name"], r["tag"] or "-", short(r["pinned"]), short(r["today"]), r["newest"] or "-",
                     r["sources"][0] + (" +%d" % (len(r["sources"]) - 1) if len(r["sources"]) > 1 else ""), r["note"]) for r in rows]
    w = [max(len(x[i]) for x in data) for i in range(len(hdr))]
    return "\n".join("  ".join(c.ljust(w[i]) for i, c in enumerate(x)).rstrip() for x in data)


def main(argv):
    ap = argparse.ArgumentParser(description="Manual pin drift report (never edits a pin; not a gate).")
    ap.add_argument("--root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--timeout", type=float, default=10.0)
    ap.add_argument("--max-requests", type=int, default=600)
    ap.add_argument("--max-tag-pages", type=int, default=5)
    ap.add_argument("--registry-map", action="append", default=[], metavar="HOST=URL")
    try:
        a = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    rmap = {}
    for m in a.registry_map:
        if "=" not in m:
            print("pin-drift: --registry-map wants HOST=URL", file=sys.stderr)
            return 2
        h, u = m.split("=", 1)
        rmap[h] = u.rstrip("/")
    if not os.path.isdir(a.root):
        print("pin-drift: --root %s is not a directory" % a.root, file=sys.stderr)
        return 2
    images, actions, bad = scan(a.root)
    budget = Budget(a.max_requests)
    rows = report_images(images, Registry(a.timeout, budget, rmap, a.max_tag_pages)) + report_actions(actions, GitHub(a.timeout, budget))
    for src, s in bad:
        rows.append(row("lock-line", s[:60], None, None, None, None, "unknown", "unparseable image.lock line (not key = value)", [src]))
    order = {"tag-moved": 0, "unknown": 1, "newer-minor": 2, "newer-patch": 3, "current": 4}
    rows.sort(key=lambda r: (order[r["class"]], r["kind"], r["name"], r["tag"] or ""))
    counts = {c: sum(1 for r in rows if r["class"] == c) for c in order}
    summary = {"images": sum(r["kind"] == "image" for r in rows), "actions": sum(r["kind"] == "action" for r in rows),
               "lock_lines_unparseable": len(bad), "requests": budget.used, "counts": counts}
    if a.json:
        print(json.dumps({"summary": summary, "pins": rows}, indent=1))
    else:
        print(table(rows))
        print("\npin-drift: %d images, %d actions, %d unparseable lock lines, %d requests; %s" % (
            summary["images"], summary["actions"], len(bad), budget.used, ", ".join("%s %d" % (k, v) for k, v in counts.items())))
        print("pin-drift: a report, not a gate -- no pin was edited; `unknown` is never `current`.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
