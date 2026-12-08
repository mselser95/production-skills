#!/usr/bin/env python3
"""lock-verify: prove a pnpm-lock.yaml (v9) against the registry's own manifests. NETWORK (or a fixture dir).

`pnpm install --frozen-lockfile` checks the lockfile against package.json and each tarball against the
lockfile's integrity, but it TRUSTS every transitive edge in `snapshots:` (pino -> atomic-sleep can be
rewritten to evil@1.0.0 and installs) and never re-checks release age. This script closes that, with no
re-resolution (a re-resolution drifts with every release; this one is a pure check of what is locked).

The lockfile and the workspace are read with PyYAML (the repo pins PyYAML==6.0.2) through a STRICT loader
(one document, duplicate keys, anchors, aliases and merge keys refused), then the LOADED structure is
validated against an exact schema (unknown keys refused). Never a hand parser: pnpm parses the real
grammar, so a second grammar is a bypass. No PyYAML -> exit 2, never a skip.

  every snapshot is keyed by its FULL key (peer suffix included); every edge and every importer version
  resolves to an existing full snapshot key, and each peer-suffix member is a direct edge of that snapshot (same name@version) or a peer
  of a dependency bubbled up into the key (declared as a peer by a package of its reachable subtree, resolved there to the same name@version).
  for every locked name@version, from the registry packument:
    * resolution.integrity == dist.integrity of that exact version
    * published at least minimumReleaseAge minutes ago (time[version]); minimumReleaseAgeExclude names are exempt
    * every edge `dep: X` is a dependency the manifest DECLARES (dependencies, optionalDependencies,
      peerDependencies); X is that same package unless the manifest declares an `npm:` alias for `dep`,
      and X's version satisfies the declared range
    * a declared non-optional, non-peer, non-bundled dependency may not be missing from the snapshot
  importers and `catalogs:` entries: the locked version is the same-named package (or `npm:` alias), satisfies
  its specifier (catalog: entries are looked up in pnpm-workspace.yaml); `link:` only for `workspace:`.
  an empty lockfile, or no packages while an importer has dependencies, fails.
FAIL CLOSED: an unsupported shape, resolution kind, range syntax or missing registry field is a failure.

usage: lock-verify.py [--root DIR] [--registry URL|file:///dir] LOCKFILE WORKSPACE_YAML
  --root DIR: when LOCKFILE does not exist, pass ("nothing to verify") only if no package.json under DIR
              (the root and the workspace `packages:` globs) declares dependencies; else fail.
  registry: npmjs or --registry. $LOCK_VERIFY_REGISTRY is honoured only with LOCK_VERIFY_SELFTEST=1.
  A file:// registry reads <dir>/<name with / as __>.json (a full packument), so the selftests run offline.
exit: 0 ok, 1 verification failed, 2 usage or PyYAML missing.
"""
import glob, gzip, json, os, re, sys, time, urllib.error, urllib.parse, urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

try:
    import yaml
except ImportError:
    print("lock-verify: PyYAML is required (pip install PyYAML==6.0.2); refusing to skip", file=sys.stderr)
    sys.exit(2)


class Fail(Exception):
    pass


# ---- semver (the subset npm ranges use; anything else raises Fail) ----
VER = re.compile(r'^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$')


def pver(s):
    m = VER.match(s)
    if not m:
        raise Fail("unsupported version %r" % s)
    pre = tuple((0, int(x)) if x.isdigit() else (1, x) for x in m.group(4).split('.')) if m.group(4) else None
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)), pre)


def cmp(a, b):
    if a[:3] != b[:3]:
        return -1 if a[:3] < b[:3] else 1
    if a[3] == b[3]:
        return 0
    if a[3] is None:
        return 1
    if b[3] is None:
        return -1
    return -1 if a[3] < b[3] else 1


PART = re.compile(r'^(?:[vV=]?)(\d+|[xX*])(?:\.(\d+|[xX*]))?(?:\.(\d+|[xX*]))?(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$')


def partial(s):
    if s in ('', '*', 'x', 'X'):
        return (None, None, None, None)
    m = PART.match(s)
    if not m:
        raise Fail("unsupported range token %r" % s)
    g = [None if (x is None or x in 'xX*') else int(x) for x in m.groups()[:3]]
    if g[0] is None or (g[1] is None and g[2] is not None):
        raise Fail("unsupported range token %r" % s)
    return (g[0], g[1], g[2], m.group(4))


def lo_of(p):
    pre = tuple((0, int(x)) if x.isdigit() else (1, x) for x in p[3].split('.')) if p[3] else None
    return (p[0], p[1] or 0, p[2] or 0, pre)


def comparators(tok):
    """one token -> list of (op, version)."""
    m = re.match(r'^(\^|~>?|>=|<=|>|<|=)?(.*)$', tok)
    op, rest = m.group(1) or '', m.group(2)
    p = partial(rest)
    if p == (None, None, None, None):
        return [] if op in ('', '=', '^', '~', '~>', '>=', '<=') else [('<', (0, 0, 0, ()))]
    lo = lo_of(p)
    maj, mi, pa = p[0], p[1], p[2]
    if op in ('', '='):
        if pa is not None:
            return [('=', lo)]
        if mi is not None:
            return [('>=', lo), ('<', (maj, mi + 1, 0, ()))]
        return [('>=', lo), ('<', (maj + 1, 0, 0, ()))]
    if op in ('~', '~>'):
        if mi is None:
            return [('>=', lo), ('<', (maj + 1, 0, 0, ()))]
        return [('>=', lo), ('<', (maj, mi + 1, 0, ()))]
    if op == '^':
        if maj != 0 or mi is None:
            hi = (maj + 1, 0, 0, ())
        elif mi != 0 or pa is None:
            hi = (0, mi + 1, 0, ())
        else:
            hi = (0, 0, pa + 1, ())
        return [('>=', lo), ('<', hi)]
    if op == '>=':
        return [('>=', lo)]
    if op == '<':
        return [('<', lo)]
    if op == '>':
        if pa is not None:
            return [('>', lo)]
        return [('>=', (maj, mi + 1, 0, ()) if mi is not None else (maj + 1, 0, 0, ()))]
    if op == '<=':
        if pa is not None:
            return [('<=', lo)]
        return [('<', (maj, mi + 1, 0, ()) if mi is not None else (maj + 1, 0, 0, ()))]
    raise Fail("unsupported range token %r" % tok)


def cmp_nopre(a, b):
    # () as a prerelease sorts BELOW every real prerelease (used for the exclusive upper bounds)
    if a[:3] != b[:3]:
        return -1 if a[:3] < b[:3] else 1
    ap, bp = a[3], b[3]
    if ap == bp:
        return 0
    if ap == ():
        return -1
    if bp == ():
        return 1
    return cmp(a, b)


def satisfies(version, rng):
    v = pver(version)
    sets = [s.strip() for s in rng.split('||')]
    for s in sets:
        s = re.sub(r'^(\S+)\s+-\s+(\S+)$', lambda m: '>=%s <=%s' % (m.group(1), m.group(2)), s)
        s = re.sub(r'(\^|~>?|>=|<=|>|<|=)\s+', r'\1', s)
        comps = []
        for tok in s.split():
            comps += comparators(tok)
        if not s.split():
            comps = []
        ok = True
        for op, c in comps:
            r = cmp_nopre(v, c)
            if not {'=': r == 0, '>=': r >= 0, '>': r > 0, '<': r < 0, '<=': r <= 0}[op]:
                ok = False
        if ok and v[3] is not None:
            ok = any(c[3] not in (None, ()) and c[:3] == v[:3] for _, c in comps)
        if ok:
            return True
    return False


# ---- strict YAML ----
class Strict(yaml.SafeLoader):
    def compose_node(self, parent, index):
        if self.check_event(yaml.AliasEvent):
            raise Fail("yaml aliases are refused")
        if getattr(self.peek_event(), 'anchor', None) is not None:
            raise Fail("yaml anchors are refused")
        return super().compose_node(parent, index)

    def construct_mapping(self, node, deep=False):
        seen = set()
        for k, _ in node.value:
            kk = self.construct_object(k, deep=True)
            if not isinstance(kk, str):
                raise Fail("non-string yaml mapping key %r refused" % (kk,))
            if kk == '<<':
                raise Fail("yaml merge keys are refused")
            if kk in seen:
                raise Fail("duplicate yaml key %r" % (kk,))
            seen.add(kk)
        return super().construct_mapping(node, deep)


def load_yaml(path):
    try:
        text = open(path, encoding='utf-8').read()
        loader = Strict(text)
        try:
            return loader.get_single_data()
        finally:
            loader.dispose()
    except Fail:
        raise
    except (yaml.YAMLError, OSError, UnicodeError) as e:
        raise Fail("%s: %s" % (path, str(e).replace("\n", " ")[:200]))


def need(x, typ, where):
    if not isinstance(x, typ) or (typ is not bool and isinstance(x, bool)):
        raise Fail("%s: expected %s, got %r" % (where, typ.__name__, x if not isinstance(x, (dict, list)) else type(x).__name__))
    return x


def strmap(x, where):
    need(x, dict, where)
    for k, v in x.items():
        need(k, str, where + " key")
        need(v, str, "%s.%s" % (where, k))
    return x


def only(d, allowed, where):
    extra = sorted(set(d) - set(allowed))
    if extra:
        raise Fail("%s: unknown key(s) %s" % (where, extra))


# ---- the lockfile (pnpm v9) ----
def parse_key(key):
    """'@s/n@1.2.3(p@1.0.0(q@2.0.0))(r@3.0.0)' -> (name, version, [member, ...]) with members the TOP-level groups."""
    i = key.find('@', 1)
    if i < 0:
        raise Fail("unparsable key %r" % key)
    name, rest = key[:i], key[i + 1:]
    j = rest.find('(')
    ver, suf = (rest, '') if j < 0 else (rest[:j], rest[j:])
    pver(ver)
    members, depth, start = [], 0, 0
    for n, ch in enumerate(suf):
        if ch == '(':
            if depth == 0:
                start = n + 1
            depth += 1
        elif ch == ')':
            depth -= 1
            if depth < 0:
                raise Fail("unbalanced peer suffix in %r" % key)
            if depth == 0:
                members.append(suf[start:n])
        elif depth == 0:
            raise Fail("junk after a peer suffix in %r" % key)
    if depth != 0:
        raise Fail("unbalanced peer suffix in %r" % key)
    return name, ver, members


def parse_lock(path):
    doc = load_yaml(path)
    if not isinstance(doc, dict):
        raise Fail("%s: empty or not a mapping" % path)
    only(doc, ['lockfileVersion', 'settings', 'importers', 'packages', 'snapshots', 'catalogs'], "lockfile")
    if doc.get('lockfileVersion') != '9.0':
        raise Fail("lockfileVersion is not '9.0'")
    if 'settings' in doc:
        st = need(doc['settings'], dict, "settings")
        only(st, ['autoInstallPeers', 'excludeLinksFromLockfile', 'injectWorkspacePackages'], "settings")
        for k, v in st.items():
            need(v, bool, "settings." + k)
    pk = need(doc.get('packages', {}) or {}, dict, "packages")
    packages = {}
    for k, v in pk.items():
        need(k, str, "packages key")
        if '(' in k:
            raise Fail("packages key with a peer suffix %r" % k)
        n, ver, _ = parse_key(k)
        need(v, dict, "packages." + k)
        only(v, ['resolution', 'engines', 'cpu', 'os', 'libc', 'hasBin', 'deprecated', 'peerDependencies',
                 'peerDependenciesMeta', 'bundledDependencies', 'requiresBuild', 'prepare'], "packages." + k)
        r = need(v.get('resolution'), dict, k + " resolution")
        if set(r) != {'integrity'} or not isinstance(r['integrity'], str) or not re.match(r'^sha512-[A-Za-z0-9+/]+={0,2}$', r['integrity']):
            raise Fail("%s: unsupported resolution (only a registry tarball with a sha512 integrity)" % k)
        packages[(n, ver)] = r['integrity']
    sn = need(doc.get('snapshots', {}) or {}, dict, "snapshots")
    snaps = {}
    for k, v in sn.items():
        need(k, str, "snapshots key")
        n, ver, members = parse_key(k)
        v = {} if v is None else need(v, dict, "snapshots." + k)
        only(v, ['dependencies', 'optionalDependencies', 'transitivePeerDependencies', 'optional'], "snapshots." + k)
        deps, opt = {}, set()
        for sec in ('dependencies', 'optionalDependencies'):
            if sec in v:
                strmap(v[sec], "snapshots.%s.%s" % (k, sec))
                for d, val in v[sec].items():
                    if d in deps:
                        raise Fail("snapshots.%s: %s listed twice" % (k, d))
                    deps[d] = val
                    if sec == 'optionalDependencies':
                        opt.add(d)
        if 'transitivePeerDependencies' in v:
            for x in need(v['transitivePeerDependencies'], list, "transitivePeerDependencies"):
                need(x, str, "transitivePeerDependencies item")
        if 'optional' in v:
            need(v['optional'], bool, "snapshots.%s.optional" % k)
        snaps[k] = {'name': n, 'ver': ver, 'deps': deps, 'opt': opt, 'members': members}
    importers = {}
    for ip, ent in need(doc.get('importers', {}) or {}, dict, "importers").items():
        need(ip, str, "importers key")
        need(ent, dict, "importers." + ip)
        only(ent, ['dependencies', 'devDependencies', 'optionalDependencies'], "importers." + ip)
        importers[ip] = {}
        for kind, sec in ent.items():
            need(sec, dict, "importers.%s.%s" % (ip, kind))
            for d, f in sec.items():
                need(d, str, "importer dep name")
                need(f, dict, "importers.%s.%s.%s" % (ip, kind, d))
                only(f, ['specifier', 'version'], "importers.%s.%s" % (ip, d))
                strmap(f, "importers.%s.%s" % (ip, d))
                if set(f) != {'specifier', 'version'}:
                    raise Fail("importer %s: %s needs specifier and version" % (ip, d))
                importers[ip][(kind, d)] = dict(f)
    lcat = {}
    for c, ent in need(doc.get('catalogs', {}) or {}, dict, "catalogs").items():
        need(c, str, "catalogs key")
        need(ent, dict, "catalogs." + c)
        for d, f in ent.items():
            need(f, dict, "catalogs.%s.%s" % (c, d))
            only(f, ['specifier', 'version'], "catalogs.%s.%s" % (c, d))
            strmap(f, "catalogs.%s.%s" % (c, d))
            lcat[(c, d)] = dict(f)
    if not packages and (any(importers.values()) or snaps):
        raise Fail("no packages, but the lockfile has importer entries or snapshots")
    if not packages and not any(importers.values()):
        raise Fail("the lockfile locks nothing")
    return packages, snaps, importers, lcat


def edge_key(d, value):
    """edge/importer value -> the FULL snapshot key it must resolve to."""
    if re.match(r'^\d', value):
        return "%s@%s" % (d, value)
    if re.match(r'^(link|file|workspace|http|https|git|github|git\+[a-z]+):', value):
        raise Fail("edge %s: %s is not a registry version" % (d, value))
    return value


# ---- the workspace (policy + catalogs) ----
def parse_workspace(path):
    doc = load_yaml(path)
    if not isinstance(doc, dict):
        raise Fail("%s: empty or not a mapping" % path)
    age = doc.get('minimumReleaseAge')
    if not isinstance(age, int) or isinstance(age, bool) or age < 0:
        raise Fail("workspace sets no integer minimumReleaseAge")
    excl = doc.get('minimumReleaseAgeExclude') or []
    need(excl, list, "minimumReleaseAgeExclude")
    for x in excl:
        if not isinstance(x, str) or '@' in x.lstrip('@') or '|' in x:
            raise Fail("unsupported minimumReleaseAgeExclude entry %r (only plain package names)" % (x,))
    cats = {'default': dict(strmap(doc.get('catalog') or {}, "catalog"))}
    for c, ent in need(doc.get('catalogs') or {}, dict, "catalogs").items():
        cats[str(c)] = dict(strmap(ent, "catalogs." + str(c)))
    return age, set(excl), cats, doc.get('packages') or []


# ---- the registry ----
def fetch(registry, name, tries=3):
    last = None
    for n in range(tries):
        try:
            if registry.startswith('file://'):
                with open(os.path.join(registry[7:], name.replace('/', '__') + '.json'), 'rb') as f:
                    return json.loads(f.read())
            req = urllib.request.Request(registry.rstrip('/') + '/' + urllib.parse.quote(name, safe='@'),
                                         headers={'Accept': 'application/json', 'Accept-Encoding': 'gzip'})
            with urllib.request.urlopen(req, timeout=30) as r:
                raw = r.read()
                if r.headers.get('Content-Encoding') == 'gzip':
                    raw = gzip.decompress(raw)
                return json.loads(raw)
        except Exception as e:  # noqa: BLE001 - any fetch/parse error is a retry, then a failure
            last = e
            if registry.startswith('file://') or (isinstance(e, urllib.error.HTTPError) and e.code in (404, 410)):
                break
            time.sleep(0.5 * (n + 1))
    raise Fail("%s: cannot read the packument (%s)" % (name, last))


def verify(lock, ws, registry):
    errs = []
    try:
        age, excl, catalogs, _ = parse_workspace(ws)
        packages, snaps, importers, lcat = parse_lock(lock)
    except Fail as e:
        return ["FAIL " + str(e)], 0, 0
    names = sorted({n for n, _ in packages})
    docs = {}
    with ThreadPoolExecutor(max_workers=16) as ex:
        for n, fut in [(n, ex.submit(fetch, registry, n)) for n in names]:
            try:
                docs[n] = fut.result()
            except Fail as e:
                errs.append("FAIL " + str(e))
    now = datetime.now(timezone.utc)

    def manifest(n, v):
        d = docs.get(n)
        m = (d or {}).get('versions', {}).get(v) if isinstance(d, dict) else None
        if not isinstance(m, dict):
            errs.append("FAIL %s@%s: not in the registry packument" % (n, v))
        return m

    for (n, v), integ in sorted(packages.items()):
        if n not in docs:
            continue
        m = manifest(n, v)
        if m is None:
            continue
        di = (m.get('dist') or {}).get('integrity')
        if di != integ:
            errs.append("FAIL %s@%s: lockfile integrity %s != registry dist.integrity %s" % (n, v, integ, di))
        if n in excl:
            continue
        t = (docs[n].get('time') or {}).get(v)
        try:
            pub = datetime.fromisoformat(t.replace('Z', '+00:00'))
        except Exception:  # noqa: BLE001
            errs.append("FAIL %s@%s: no publish time in the packument (age cannot be proven)" % (n, v))
            continue
        mins = (now - pub).total_seconds() / 60
        if mins < age:
            errs.append("FAIL %s@%s: published %s, %d min ago, younger than minimumReleaseAge %d" % (n, v, t, mins, age))

    def resolve(label, d, value):
        """-> (name, version) of the existing full snapshot key `value` of dep `d` resolves to."""
        key = edge_key(d, value)
        if key not in snaps:
            raise Fail("%s: %s -> %s resolves to no snapshot key %r" % (label, d, value, key))
        s = snaps[key]
        if (s['name'], s['ver']) not in packages:
            raise Fail("%s: %s is not a locked package" % (label, key))
        return s['name'], s['ver']

    def child_keys(sn):
        out = []
        for d, val in sn['deps'].items():
            try:
                ck = edge_key(d, val)
            except Fail:
                continue
            if ck in snaps:
                out.append(ck)
        return out

    def propagated(key, pn, bv):
        """True when the member `pn@bv` of `key`'s peer suffix is a peer of a dependency that pnpm bubbled up into this key: a snapshot REACHABLE through
        `key`'s dependencies carries `pn@bv` in its own key's suffix AND its package declares `pn` in peerDependencies (the registry manifest), and EVERY
        snapshot on the way (between `key` and that package) carries the same member in its own key too, which is how a peer is bubbled up. The walk only
        goes through snapshots that carry the member, so a deep declarer behind an intermediate that does not carry it never counts."""
        seen, stack = {key}, child_keys(snaps[key])
        while stack:
            ck = stack.pop()
            if ck in seen:
                continue
            seen.add(ck)
            cs = snaps[ck]
            carries = False
            for m2 in cs['members']:
                k2 = m2.find('@', 1)
                if k2 > 0 and m2[:k2] == pn and m2[k2 + 1:].split('(', 1)[0] == bv:
                    carries = True
                    d2 = docs.get(cs['name'])
                    mm = ((d2 or {}).get('versions') or {}).get(cs['ver']) if isinstance(d2, dict) else None
                    if isinstance(mm, dict) and isinstance(mm.get('peerDependencies'), dict) and pn in mm['peerDependencies']:
                        return True
            if carries:
                stack.extend(child_keys(cs))
        return False

    edges = 0
    for key, s in sorted(snaps.items()):
        n, v = s['name'], s['ver']
        label = "snapshot " + key
        if (n, v) not in packages:
            errs.append("FAIL %s: a snapshot without a packages entry" % label)
            continue
        for mem in s['members']:
            k = mem.find('@', 1)
            try:
                if k < 0:
                    raise Fail("%s: unparsable peer suffix member %r" % (label, mem))
                pn, pv = mem[:k], mem[k + 1:]
                bv = pv.split('(', 1)[0]
                val = s['deps'].get(pn)
                # (a) a DIRECT edge to the same name@version (the edge value may carry its own nested suffix, which is that
                # snapshot's own business: it is a full key that is verified in its own turn); else (b) a peer of a dependency that
                # pnpm bubbled up into this key: declared as a peer by a package of this snapshot's reachable subtree, resolved there
                # to the same name@version
                if val is not None and val.split('(', 1)[0] in (bv, mem.split('(', 1)[0]):
                    pass
                elif not propagated(key, pn, bv):
                    raise Fail("%s: peer suffix member %r is not an edge of this snapshot, and no package reachable through its dependencies declares %s as a peer resolved to %s@%s" % (label, mem, pn, pn, bv))
            except Fail as e:
                errs.append("FAIL " + str(e))
        m = manifest(n, v) if n in docs else None
        if m is None:
            continue
        decl = {}
        for sec in ('peerDependencies', 'optionalDependencies', 'dependencies'):
            for d, r in (m.get(sec) or {}).items():
                decl[d] = (r, sec)
        for d, val in sorted(s['deps'].items()):
            edges += 1
            try:
                if d not in decl:
                    raise Fail("%s: edge %s -> %s is not a dependency its manifest declares" % (label, d, val))
                tn, tv = resolve(label, d, val)
                rng = decl[d][0]
                want = d
                if not isinstance(rng, str):
                    raise Fail("%s: manifest range of %s is not a string" % (label, d))
                if rng.startswith('npm:'):
                    body = rng[4:]
                    j = body.find('@', 1)
                    if j < 0:
                        raise Fail("%s: unparsable npm: alias %r" % (label, rng))
                    want, rng = body[:j], body[j + 1:]
                if tn != want:
                    raise Fail("%s: edge %s -> %s@%s, but its manifest declares %s (%s)" % (label, d, tn, tv, want, decl[d][0]))
                if not satisfies(tv, rng):
                    raise Fail("%s: edge %s -> %s@%s does not satisfy the declared range %r" % (label, d, tn, tv, rng))
                # a name declared as a dependency AND as a peer must satisfy BOTH ranges: which one pnpm resolved it by is lockfile-controlled
                # (the key's peer suffix), so the lock never picks the looser one
                prng = (m.get('peerDependencies') or {}).get(d)
                if isinstance(prng, str) and prng != decl[d][0] and not prng.startswith('npm:') and not satisfies(tv, prng):
                    raise Fail("%s: edge %s -> %s@%s does not satisfy the declared peer range %r" % (label, d, tn, tv, prng))
            except Fail as e:
                errs.append("FAIL " + str(e))
        bl = m.get('bundleDependencies') or m.get('bundledDependencies') or []
        bundled = set(bl) if isinstance(bl, list) else set()
        for d, (r, sec) in sorted(decl.items()):
            if sec == 'dependencies' and d not in s['deps'] and d not in bundled:
                errs.append("FAIL %s: declared dependency %s is missing from its snapshot" % (label, d))

    def check_ref(label, d, spec, ver, base_only=False):
        if ver.startswith('link:'):
            if not spec.startswith('workspace:'):
                raise Fail("%s: %s is a link: but its specifier %r is not workspace:" % (label, d, spec))
            return
        if spec.startswith('catalog:'):
            cat = spec[8:] or 'default'
            if d not in catalogs.get(cat, {}):
                raise Fail("%s: %s: catalog %r has no entry" % (label, d, cat))
            spec = catalogs[cat][d]
        if base_only:  # a lockfile `catalogs:` version is the bare name@version, with no peer suffix and no snapshot of its own
            key = edge_key(d, ver)
            tn, tv, mem = parse_key(key)
            if mem or (tn, tv) not in packages:
                raise Fail("%s: %s -> %s is not a locked package" % (label, d, ver))
        else:
            tn, tv = resolve(label, d, ver)
        want = d
        if spec.startswith('npm:'):
            j = spec[4:].find('@', 1)
            if j < 0:
                raise Fail("%s: unparsable alias specifier %r" % (label, spec))
            want, spec = spec[4:][:j], spec[4:][j + 1:]
        if tn != want or not satisfies(tv, spec):
            raise Fail("%s: %s -> %s@%s does not match its specifier %r" % (label, d, tn, tv, spec))

    for ip, ent in sorted(importers.items()):
        for (kind, d), f in sorted(ent.items()):
            edges += 1
            try:
                check_ref("importer " + ip, d, f['specifier'], f['version'])
            except Fail as e:
                errs.append("FAIL " + str(e))
    for (c, d), f in sorted(lcat.items()):
        edges += 1
        try:
            want = catalogs.get(c, {}).get(d)
            if want is None or f['specifier'] != want:
                raise Fail("catalogs.%s.%s: specifier %r is not the workspace catalog entry %r" % (c, d, f['specifier'], want))
            check_ref("catalog " + c, d, want, f['version'], True)
        except Fail as e:
            errs.append("FAIL " + str(e))
    return errs, len(packages), edges


def declares_deps(root, ws):
    try:
        _, _, _, globs = parse_workspace(ws)
    except Fail:
        globs = []
    files = [os.path.join(root, 'package.json')]
    for g in globs if isinstance(globs, list) else []:
        if isinstance(g, str):
            files += glob.glob(os.path.join(root, g, 'package.json'))
    found = []
    for f in files:
        if not os.path.isfile(f):
            continue
        try:
            pj = json.load(open(f))
        except Exception:  # noqa: BLE001
            found.append(f + " (unreadable)")
            continue
        if isinstance(pj, dict) and any(pj.get(k) for k in ('dependencies', 'devDependencies', 'optionalDependencies')) or not isinstance(pj, dict):
            found.append(f)
    return found


def main(argv):
    args = argv[1:]
    registry = 'https://registry.npmjs.org'
    if os.environ.get('LOCK_VERIFY_SELFTEST') == '1' and os.environ.get('LOCK_VERIFY_REGISTRY'):
        registry = os.environ['LOCK_VERIFY_REGISTRY']
    root = None
    for flag in ('--registry', '--root'):
        if flag in args:
            i = args.index(flag)
            if i + 1 >= len(args):
                print(__doc__, file=sys.stderr)
                return 2
            if flag == '--registry':
                registry = args[i + 1]
            else:
                root = args[i + 1]
            del args[i:i + 2]
    if len(args) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    if not os.path.exists(args[0]) and root is not None:
        found = declares_deps(root, args[1])
        if found:
            print("lock-verify: FAIL no %s, but these declare dependencies: %s" % (args[0], ", ".join(found)), file=sys.stderr)
            return 1
        print("lock-verify: no lockfile and no package.json declares dependencies, nothing to verify")
        return 0
    errs, npk, ned = verify(args[0], args[1], registry)
    if errs:
        for e in errs[:40]:
            print("lock-verify: " + e, file=sys.stderr)
        print("lock-verify: FAIL (%d finding(s)%s)" % (len(errs), "" if len(errs) <= 40 else ", showing 40 of %d" % len(errs)), file=sys.stderr)
        return 1
    print("lock-verify: ok (%d packages, %d edges proven against the registry)" % (npk, ned))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
