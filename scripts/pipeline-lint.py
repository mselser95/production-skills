#!/usr/bin/env python3
"""pipeline-lint.py -- lint _shared/pipeline.yaml, the prod-* pipeline as a graph (gate `pipeline-graph`).

The pipeline order and hand-offs live in prose spread over the SKILL.md files; _shared/pipeline.yaml is the machine-readable
copy, every entry citing the prose line it was derived from. This script lints that graph (the idea of strongdm/attractor and
warpdotdev/open-factory-spec: a factory is a graph and a graph can be linted; the spec here is our own). No dependencies.

Rules (the name in brackets is what a finding and a `known:` entry call it):
  [consumes]       an artifact a stage consumes is produced by the stage it is handed from (or an ancestor of it), or is
                   `external`. A gate's retry edge and a stage's `back:` transitions return to earlier work and carry no data. A stage with no incoming transition needs a producer somewhere, or `external`.
  [gate-retry]     a gate names an existing `at` stage and an existing `retry` stage.
  [gate-bound]     a gate carries max_iterations: a positive integer, or `human`.
  [reachable]      every stage is reachable from an `entry` stage.
  [dead-end]       a stage with no outgoing transition is marked `exit`.
  [format-exists]  every `format:` of an artifact is a file _shared/formats/<f>.md or <f>.schema.json.
  [skill-exists]   every stage's `skill` is a directory of the repo with a SKILL.md.
  [refs]           every id a stage, gate or artifact list mentions is declared.
  [cited]          every entry line carries a `path:line` citation, and each citation resolves (file exists, line in range).
  [known]          a `known: "<rule> F<n>"` entry must still fire its rule (else it is stale) and F<n> must be listed in
                   notes/cycles/2026-12-16-pipeline-graph.md.
A finding covered by a matching `known:` is printed as KNOWN and does not fail. Exit 0 clean, 1 findings, 2 tool error.
usage: pipeline-lint.py [--root DIR] [--pipeline FILE]
"""
import os
import re
import sys

NOTES = "notes/cycles/2026-12-16-pipeline-graph.md"
CITE = re.compile(r"([A-Za-z0-9_./-]+\.(?:md|yml|yaml|sh|py|json|tsv)):(\d+)(?:-(\d+))?")


class ParseError(Exception):
    pass


def strip_comment(line):
    inq = None
    for i, ch in enumerate(line):
        if inq:
            if ch == inq:
                inq = None
        elif ch in "\"'":
            inq = ch
        elif ch == "#" and (i == 0 or line[i - 1] in " \t"):
            return line[:i], line[i + 1:]
    return line, ""


class Flow:
    """A tiny parser for `{k: v, k: [a, b]}` flow collections and scalars."""

    def __init__(self, s):
        self.s, self.i = s, 0

    def ws(self):
        while self.i < len(self.s) and self.s[self.i] in " \t":
            self.i += 1

    def value(self):
        self.ws()
        if self.i >= len(self.s):
            raise ParseError("value expected")
        c = self.s[self.i]
        if c == "{":
            return self.mapping()
        if c == "[":
            return self.seq()
        if c in "\"'":
            j = self.s.find(c, self.i + 1)
            if j < 0:
                raise ParseError("unterminated string")
            v = self.s[self.i + 1:j]
            self.i = j + 1
            return v
        j = self.i
        while j < len(self.s) and self.s[j] not in ",]}":
            j += 1
        raw = self.s[self.i:j].strip()
        self.i = j
        return scalar(raw)

    def seq(self):
        self.i += 1
        out = []
        while True:
            self.ws()
            if self.i < len(self.s) and self.s[self.i] == "]":
                self.i += 1
                return out
            out.append(self.value())
            self.ws()
            if self.i < len(self.s) and self.s[self.i] == ",":
                self.i += 1
            elif not (self.i < len(self.s) and self.s[self.i] == "]"):
                raise ParseError("',' or ']' expected")

    def mapping(self):
        self.i += 1
        out = {}
        while True:
            self.ws()
            if self.i < len(self.s) and self.s[self.i] == "}":
                self.i += 1
                return out
            j = self.s.find(":", self.i)
            if j < 0:
                raise ParseError("key expected")
            key = self.s[self.i:j].strip()
            self.i = j + 1
            out[key] = self.value()
            self.ws()
            if self.i < len(self.s) and self.s[self.i] == ",":
                self.i += 1
            elif not (self.i < len(self.s) and self.s[self.i] == "}"):
                raise ParseError("',' or '}' expected")


def scalar(raw):
    if re.fullmatch(r"-?\d+", raw):
        return int(raw)
    if raw in ("true", "false"):
        return raw == "true"
    return raw


def load(path):
    """-> (top, sections): top scalars, sections {name: [(lineno, entry, comment)]}."""
    top, sections, cur = {}, {}, None
    for n, line in enumerate(open(path, encoding="utf-8").read().split("\n"), 1):
        body, comment = strip_comment(line)
        if not body.strip():
            continue
        try:
            if body.startswith("  - "):
                if cur is None:
                    raise ParseError("entry outside a section")
                f = Flow(body[4:].strip())
                v = f.value()
                f.ws()
                if f.i != len(f.s) or not isinstance(v, dict):
                    raise ParseError("one flow map per entry line")
                sections[cur].append((n, v, comment))
            elif not body.startswith(" "):
                key, _, rest = body.partition(":")
                if rest.strip():
                    top[key.strip()] = scalar(rest.strip())
                else:
                    cur = key.strip()
                    sections[cur] = []
            else:
                raise ParseError("unexpected indentation")
        except ParseError as e:
            raise ParseError("%s:%d: %s" % (path, n, e))
    return top, sections


def lines_of(root, rel, cache={}):
    p = os.path.join(root, rel)
    if p not in cache:
        try:
            with open(p, encoding="utf-8", errors="replace") as fh:
                cache[p] = sum(1 for _ in fh)
        except OSError:
            cache[p] = None
    return cache[p]


def lint(root, pipeline):
    """-> list of (rule, entry_id, message); each entry may carry `known`."""
    top, sec = load(pipeline)
    found = []  # (rule, entry, msg)

    def add(rule, entry, msg):
        found.append((rule, entry, msg))

    def entries(name):
        return [(n, e, c) for (n, e, c) in sec.get(name, [])]

    external = {e.get("id") for _, e, _ in entries("external")}
    arts = {}
    for _, e, _ in entries("artifacts"):
        arts[e.get("id")] = e
    stages = {}
    for _, e, _ in entries("stages"):
        stages[e.get("id")] = e
    gates = entries("gates")
    all_entries = [(sn, n, e, c) for sn in ("external", "artifacts", "stages", "gates") for (n, e, c) in entries(sn)]
    known = {}  # entry id -> (rule, F, entry)
    for sn, n, e, c in all_entries:
        eid = e.get("id", "line%d" % n)
        # [cited]
        cites = CITE.findall(c)
        if not cites:
            add("cited", eid, "line %d: no `path:line` citation in the trailing comment" % n)
        for f, a, b in cites:
            hi = int(b or a)
            ln = lines_of(root, f)
            if ln is None:
                add("cited", eid, "line %d: cited file %s does not exist" % (n, f))
            elif int(a) < 1 or hi > ln or int(a) > hi:
                add("cited", eid, "line %d: %s:%s is outside the file (%d lines)" % (n, f, a + ("-" + b if b else ""), ln))
        if "known" in e:
            m = re.fullmatch(r"([a-z-]+) (F\d+)", str(e["known"]))
            if not m:
                add("known", eid, "line %d: known must be \"<rule> F<n>\"" % n)
            else:
                known[eid] = (m.group(1), m.group(2))

    # [skill-exists], [refs] on stages
    produced_by = {}
    for sid, st in stages.items():
        sk = st.get("skill")
        if not sk or not os.path.isfile(os.path.join(root, str(sk), "SKILL.md")):
            add("skill-exists", sid, "skill %r has no %s/SKILL.md" % (sk, sk))
        for key in ("consumes", "consumes_optional", "produces"):
            for a in st.get(key, []) or []:
                if a not in arts and a not in external:
                    add("refs", sid, "%s names undeclared artifact %r" % (key, a))
        for a in st.get("produces", []) or []:
            produced_by.setdefault(a, set()).add(sid)
        for t in st.get("next", []) or []:
            if t not in stages:
                add("refs", sid, "next names unknown stage %r" % t)
    for a in external:
        if a in arts:
            add("refs", a, "%r is declared both external and artifact" % a)

    # [format-exists]
    fdir = os.path.join(root, "_shared", "formats")
    for aid, a in arts.items():
        f = a.get("format")
        if f and not (os.path.isfile(os.path.join(fdir, f + ".md")) or os.path.isfile(os.path.join(fdir, f + ".schema.json"))):
            add("format-exists", aid, "format %r has no _shared/formats/%s.md or %s.schema.json" % (f, f, f))

    # gates: [gate-retry] [gate-bound] and the retry edge
    edges = {sid: set(st.get("next", []) or []) for sid, st in stages.items()}
    back = {sid: set(st.get("back", []) or []) for sid, st in stages.items()}  # returns to earlier work: no dataflow
    for sid, st in stages.items():
        for t in st.get("back", []) or []:
            if t not in stages:
                add("refs", sid, "back names unknown stage %r" % t)
            else:
                edges[sid].add(t)
    for n, g, _ in gates:
        gid = g.get("id", "line%d" % n)
        at, retry = g.get("at"), g.get("retry")
        if at not in stages:
            add("gate-retry", gid, "gate at unknown stage %r" % at)
            continue
        if retry not in stages:
            add("gate-retry", gid, "gate has no retry target that is a stage (got %r)" % (retry,))
        else:
            edges[at].add(retry)
            back[at].add(retry)
        mi = g.get("max_iterations")
        if not ((isinstance(mi, int) and not isinstance(mi, bool) and mi > 0) or mi == "human"):
            add("gate-bound", gid, "gate has no bound (max_iterations: positive integer or human; got %r)" % (mi,))

    # [reachable], [dead-end]
    seen, todo = set(), [s for s, st in stages.items() if st.get("entry")]
    while todo:
        s = todo.pop()
        if s in seen:
            continue
        seen.add(s)
        todo.extend(t for t in edges.get(s, ()) if t in stages)
    for sid, st in stages.items():
        if sid not in seen:
            add("reachable", sid, "unreachable: no entry stage reaches it")
        if not edges[sid] and not st.get("exit"):
            add("dead-end", sid, "no outgoing transition and not marked exit")

    # [consumes]: the artifact must be on hand at the hand-off
    preds = {s: set() for s in stages}
    for a, outs in edges.items():
        for b in outs:
            if b in preds and b not in back[a]:
                preds[b].add(a)

    def ancestors_or_self(s):
        out, todo = set(), [s]
        while todo:
            x = todo.pop()
            if x in out:
                continue
            out.add(x)
            todo.extend(preds.get(x, ()))
        return out

    anc = {s: ancestors_or_self(s) for s in stages}

    def avail(s):
        got = set(external)
        for x in anc[s]:
            got.update(stages[x].get("produces", []) or [])
        return got

    for sid, st in stages.items():
        need = st.get("consumes", []) or []
        if preds[sid]:
            for a in sorted(preds[sid]):
                miss = [x for x in need if x not in avail(a)]
                if miss:
                    add("consumes", sid, "handed from %s, which has no %s upstream (consumes %s)" % (a, "/".join(miss), ", ".join(need)))
        else:
            for x in need:
                if x not in external and not (produced_by.get(x, set()) - {sid}):
                    add("consumes", sid, "consumes %r and nothing produces it and it is not external" % x)

    # [known]: apply, then stale / unlisted
    notes = ""
    try:
        notes = open(os.path.join(root, NOTES), encoding="utf-8").read()
    except OSError:
        pass
    out_known, out_fail = [], []

    def addk(rule, eid, msg):
        out_fail.append((rule, eid, msg))

    fired = set()
    for rule, eid, msg in found:
        if eid in known and known[eid][0] == rule:
            fired.add(eid)
            out_known.append((rule, eid, known[eid][1], msg))
        else:
            out_fail.append((rule, eid, msg))
    for eid, (rule, f) in known.items():
        if eid not in fired:
            addk("known", eid, "stale: `known: %s %s` but rule %s no longer fires here; delete it" % (rule, f, rule))
        if not re.search(r"\b%s\b" % f, notes):
            addk("known", eid, "%s is not listed in %s" % (f, NOTES))
    return out_fail, out_known


def main(argv):
    root = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    pipeline = None
    i = 0
    while i < len(argv):
        if argv[i] == "--root" and i + 1 < len(argv):
            root = argv[i + 1]
            i += 2
        elif argv[i] == "--pipeline" and i + 1 < len(argv):
            pipeline = argv[i + 1]
            i += 2
        else:
            sys.stderr.write("usage: pipeline-lint.py [--root DIR] [--pipeline FILE]\n")
            return 2
    pipeline = pipeline or os.path.join(root, "_shared", "pipeline.yaml")
    try:
        fails, known = lint(root, pipeline)
    except (OSError, ParseError) as e:
        sys.stderr.write("pipeline-lint: %s\n" % e)
        return 2
    for rule, eid, f, msg in known:
        print("KNOWN %s [%s] %s: %s" % (f, rule, eid, msg))
    for rule, eid, msg in fails:
        sys.stderr.write("pipeline-lint: FAIL [%s] %s: %s\n" % (rule, eid, msg))
    print("pipeline-lint: %d finding(s), %d known" % (len(fails), len(known)))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
