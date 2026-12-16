"""skill-weight core: see skill-weight.sh for the why, the rules and the exit codes.
Run through the wrapper, which checks python3 + PyYAML first."""
import datetime
import hashlib
import os
import re
import subprocess
import sys

import yaml

SKILLS = ["prod-spec", "prod-review", "prod-incident", "prod-implement",
          "prod-test-synth", "prod-ops", "prod-curate", "prod-bootstrap", "prod-new",
          "prod-architect", "prod-db-expert"]
MAX_LINES, RATCHET_PCT = 500, 5
# Claude Code truncates a skill to 20,000 characters after a conversation compacts, so text past that
# silently vanishes mid-task (obra/superpowers fails any SKILL.md >= 20,000 for the same reason).
# An absolute ceiling, independent of the baseline ratchet: FAIL at MAX_CHARS, warn from WARN_CHARS.
MAX_CHARS, WARN_CHARS = 20000, 16000
CEILINGS = {"eager": 64000, "reachable": 128000}
SETS = ("eager", "reachable")
ANCHOR = "Read `references/preamble.md` first"
FORMAT_ERR = "baseline format is older than this probe: re-record with `make skill-weight-baseline`"
RERECORD = "re-record with `make skill-weight-baseline` if intended"
# One regex, whole body, any form (backticked, bare, ./, link target, <skill>/ prefix).
# `*` not `+`: a bare `references/` (the whole directory) must match, not vanish.
REF_RE = re.compile(r"(?<![A-Za-z0-9_])references/[A-Za-z0-9_./-]*")
GLOB = "*?[{"  # a glob mention orders every file it matches read, exactly as a directory does
GLOB_TAIL_RE = re.compile(r"[^\s`'\")<>]*")
PROBES = "references/probes/"  # where a skill's RUN scripts are linked; the path alone does not make a probe
# `references` as a whole backticked token or a link target (plain, <angle-bracketed> or followed by a
# title), with or without a leading <dir>/ and a trailing /, any case (same directory on a
# case-insensitive filesystem). `references.md`, `my_references` and a heading do not match.
DIR_TOKEN_RE = re.compile(r"`((?:[^`\s]*/)?references/?)`"
                          r"|\]\(\s*<?((?:[^)\s>]*/)?references/?)>?(?:\s+[\"'][^)]*)?\s*\)", re.I)
# ON-DEMAND: `<!-- on-demand: references/a.md references/b.md -->` in SKILL.md declares files the skill loads
# BY NAME only. Reported, in the file list (so the ratchet still sees them), but their bytes are not gated.
# Each must also be named in the body (the routing table) and may not be in the read-first paragraph.
OD_RE = re.compile(r"<!-- on-demand:(.*?)-->", re.S)
FENCE_RE = re.compile(r"^(```|~~~).*?^\1[^\n]*$", re.S | re.M)  # a declaration inside a fence is an example, not a declaration
# Per-file cap for on-demand files: they are not summed, so without a cap one file could grow without
# bound. 48,000 keeps the largest declared file (sqlserver.md, 41,771) under it with room to grow.
ONDEMAND_FILE_CAP = 48000
WRAP_RE = re.compile(r"(references/[A-Za-z0-9_./-]*-)[ \t]*\n[ \t]*")  # path wrapped after a hyphen
TICK_RE = re.compile(r"`(references/[^`\s]+)`")
HEADER = ["skill", "SKILL.md lines", "SKILL.md bytes", "eager bytes", "reachable bytes",
          "eager probe bytes", "reachable probe bytes", "eager tokens", "reachable tokens",
          "eager files", "reachable files"]

tokens = lambda b: (b + 2) // 4


def slurp(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def refs_in(text):
    """Every references/<path> mention, as (start, end, path); trailing dots dropped. A bare
    `references/` and a glob (`references/*.md`, `{a,b}`, `?`, `[x]`) are returned like any
    other path: they resolve to no file, so measure() fails them."""
    out = []
    for m in REF_RE.finditer(text):
        end = m.end()
        if text[end:end + 1] and text[end] in GLOB:
            end = GLOB_TAIL_RE.match(text, end).end()
            path = text[m.start():end]
        else:
            raw = m.group(0)
            last = raw.rsplit("/", 1)[-1]
            # a last segment made only of dots is `.` or `..`, not sentence punctuation: keep it
            path = raw if last and not last.strip(".") else raw.rstrip(".")
            end = m.start() + len(path)
        out.append((m.start(), end, path))
    return out


def dotted(ref):
    """True when a mention has a `.` or `..` segment: it names its file indirectly."""
    return any(seg in (".", "..") for seg in ref.split("/"))


def is_probe(root, skill, ref, real):
    """A PROBE is a script the skill RUNS, so its source is not read context. All must hold:
    the mention is under references/probes/ with no `.`/`..` segment; its REAL path (links
    resolved) is inside a probe HOME; and it is an executable regular file named *.sh.
    Probe homes: the repo's _shared/probes/ always; the skill's own references/probes/ ONLY
    when <root>/_shared/probes does not exist (an INSTALLED copy, where those are real files).
    In the source repo every entry there is a link into _shared/probes/, so a real file
    there is never legitimate: it is an ordinary reference and is counted."""
    if not ref.startswith(PROBES) or dotted(ref):
        return False
    if not (os.path.isfile(real) and os.access(real, os.X_OK) and real.endswith(".sh")):
        return False
    shared = os.path.join(root, "_shared", "probes")
    homes = [os.path.realpath(shared)]
    if not os.path.isdir(shared):
        homes.append(os.path.realpath(os.path.join(root, skill, "references", "probes")))
    return any(real.startswith(h + os.sep) for h in homes)


def probe_note(skill, ref, real):
    """Why a mention under references/probes/ is counted, actionably."""
    base = "note: %s %s is not an executable .sh under _shared/probes: counted as read context" % (skill, ref)
    if os.path.isfile(real) and real.endswith(".sh") and not os.access(real, os.X_OK):
        base += " (it is not executable: `chmod +x` it if the skill runs it)"
    return base


def eager_paragraph(text):
    for para in re.split(r"\n[ \t]*\n", text):
        flat = " ".join(para.split())
        if ANCHOR in flat:
            return flat
    return None


def eager_refs(flat):
    """Backticked references/ paths in the anchor paragraph, conditional units dropped.
    A UNIT ends at . ! ? (then whitespace) or at ';'. Dashes do not end it. A unit is
    conditional when it begins with "If ", contains "also read" or contains "only where";
    then EVERY reference in it is dropped, on either side of a dash."""
    flat = flat.replace("e.g.", "e_g_").replace("i.e.", "i_e_")
    out = []
    for unit in re.split(r"(?<=[.!?])\s+|;", flat):
        c = unit.strip()
        if c.startswith("If ") or "also read" in c or "only where" in c:
            continue
        for ref in TICK_RE.findall(c):
            if ref not in out:
                out.append(ref)
    return out


def unticked(flat):
    """Mentions in the anchor paragraph that are not exactly a backticked `references/<path>`."""
    bad = []
    for s, e, path in refs_in(flat):
        if not (s > 0 and flat[s - 1] == "`" and flat[e:e + 1] == "`"):
            bad.append(path)
    return bad


def resolve(root, skill, ref):
    p = os.path.join(root, skill, ref)
    if os.path.isfile(p) and os.access(p, os.R_OK):  # isfile follows links
        return os.path.realpath(p), os.path.getsize(p)  # the TARGET's size
    return None, 0


def measure(root, skills=SKILLS):
    rows, problems, found = {}, {}, 0
    for s in skills:
        problems[s] = []
        md = os.path.join(root, s, "SKILL.md")
        if not os.path.isfile(md):
            problems[s].append("no readable %s/SKILL.md -- a skill without its entrypoint weighs nothing and loads as nothing" % s)
            continue
        found += 1
        text = slurp(md)
        lines = len(text.splitlines())
        chars = len(text)
        size_note = None
        text = WRAP_RE.sub(r"\1", text)
        size = os.path.getsize(md)
        if chars >= MAX_CHARS:
            problems[s].append("SKILL.md is %d characters, at or over the %d-character ceiling: Claude Code truncates a skill to %d characters "
                               "after a conversation compacts, so the rest silently vanishes mid-task; move self-contained sections to references/"
                               % (chars, MAX_CHARS, MAX_CHARS))
        elif chars >= WARN_CHARS:
            size_note = ("note: %s SKILL.md is %d characters, in the warning band (>= %d; FAIL at %d, the post-compaction truncation limit)"
                         % (s, chars, WARN_CHARS, MAX_CHARS))
        if lines > MAX_LINES:
            problems[s].append("SKILL.md is %d lines, over the %d-line ceiling (agentskills.io/specification)" % (lines, MAX_LINES))
        fences = [(m.start(), m.end()) for m in FENCE_RE.finditer(text)]
        decls = [m for m in OD_RE.finditer(text) if not any(a <= m.start() < b for a, b in fences)]
        od = set()
        for m in decls:
            for tok in m.group(1).split():
                if re.fullmatch(r"references/[A-Za-z0-9_-][A-Za-z0-9_.-]*", tok) and not dotted(tok):
                    od.add(tok)
                else:
                    problems[s].append("on-demand declaration %r is not a file directly under this skill's references/" % tok)
        for m in reversed(decls):
            text = text[:m.start()] + text[m.end():]
        for tok in sorted(od):
            real, _ = resolve(root, s, tok)
            if real is None:
                problems[s].append("on-demand declaration %s does not resolve to a readable file" % tok)
            elif os.path.islink(os.path.join(root, s, tok)) or real != os.path.join(os.path.realpath(os.path.join(root, s)), tok):
                problems[s].append("on-demand declaration %s is a link or an alias: declare the real file, never a path that leads to another" % tok)
        mentioned, odb = [], 0
        for _, _, p in refs_in(text):
            if p not in mentioned:
                mentioned.append(p)
        seen, reach, unresolved = {os.path.realpath(md)}, ["SKILL.md"], []
        reach_bytes, rprobes, notes, noted = size, 0, ([size_note] if size_note else []), set()
        for m in DIR_TOKEN_RE.finditer(text):
            tok = m.group(1) or m.group(2)
            problems[s].append("mentioned %s names the whole references directory, which orders every file in it read and cannot be measured: name the files explicitly" % tok)
        for p in sorted(od - set(mentioned)):
            problems[s].append("%s is declared on-demand but not named in the body (the routing table)" % p)
        for ref in sorted(mentioned, key=lambda r: (r in od, r)):  # undeclared first: an alias cannot shadow a counted file
            if dotted(ref):
                problems[s].append("mentioned %s has a `.` or `..` segment: name the file by its direct path" % ref)
                continue
            real, n = resolve(root, s, ref)
            if real is None:
                unresolved.append(ref)
            elif real not in seen:
                seen.add(real)
                reach.append(ref)
                if is_probe(root, s, ref, real):
                    rprobes += n
                elif ref in od:
                    odb += n
                    if n > ONDEMAND_FILE_CAP:
                        problems[s].append("on-demand %s is %d bytes, over the %d per-file cap: split it" % (ref, n, ONDEMAND_FILE_CAP))
                else:
                    reach_bytes += n
                    if ref.startswith(PROBES) and ref not in noted:
                        noted.add(ref)
                        notes.append(probe_note(s, ref, real))
        for ref in unresolved:
            hint = ""
            if ref.endswith("/") or any(c in ref for c in GLOB):
                hint = "; a directory or glob mention orders every file in it read and cannot be measured: name the files explicitly"
            problems[s].append("mentioned %s does not resolve to a readable file (dangling link, directory or typo)%s" % (ref, hint))
        # Defence in depth: the anchor paragraph itself mentions references/preamble.md, so a
        # skill with no mention at all already fails "no paragraph contains" below.
        if len(reach) == 1 and not unresolved and not any(dotted(r) for r in mentioned):
            problems[s].append("no references/ mention found -- every skill mentions at least references/preamble.md, so the rule went blind")
        para = eager_paragraph(text)
        eager, eager_bytes, eprobes = ["SKILL.md"], size, 0
        if para is None:
            problems[s].append("no paragraph contains %r -- the opening read-first order is gone or reworded" % ANCHOR)
        else:
            for p in unticked(para):
                problems[s].append("the read-first paragraph mentions %s outside backticks; write it as `references/<path>` or the eager rule cannot see it" % p)
            erefs = eager_refs(para)
            odreal = {resolve(root, s, d)[0] for d in od} - {None}
            problems[s] += ["the read-first paragraph orders %s, declared on-demand" % r
                            for r in sorted(set(erefs)) if resolve(root, s, r)[0] in odreal]
            if not erefs:
                problems[s].append("the eager rule matched no reference -- every skill orders at least references/preamble.md, so the rule went blind (or the opening paragraph lost its read-first order)")
            eseen = {os.path.realpath(md)}
            for ref in erefs:
                if dotted(ref):
                    continue  # already failed above; never resolved, so it cannot displace a file
                real, n = resolve(root, s, ref)
                if real is not None and real not in eseen:
                    eseen.add(real)
                    eager.append(ref)
                    if is_probe(root, s, ref, real):
                        eprobes += n
                        problems[s].append("the read-first paragraph orders %s, a probe: \"read first\" is not \"run\"; move the mention to the step that runs it" % ref)
                    else:
                        eager_bytes += n
        rows[s] = dict(lines=lines, size=size, eager=eager, eager_bytes=eager_bytes,
                       eager_probes=eprobes, notes=notes, reachable=reach, reachable_bytes=reach_bytes,
                       reachable_probes=rprobes, ondemand=odb)
    return rows, problems, found


def table_lines(rows, skills=SKILLS):
    out = ["| " + " | ".join(HEADER) + " |", "|" + "---|" * len(HEADER)]
    for s in skills:
        r = rows[s]
        out.append("| %s | %d | %d | %d | %d | %d | %d | %d | %d | %s | %s |" % (
            s, r["lines"], r["size"], r["eager_bytes"], r["reachable_bytes"], r["eager_probes"],
            r["reachable_probes"], tokens(r["eager_bytes"]), tokens(r["reachable_bytes"]),
            ", ".join(sorted(r["eager"])), ", ".join(sorted(r["reachable"]))))
    return out


def checksum(lines):
    return hashlib.sha256("\n".join(lines).encode("utf-8")).hexdigest()


# ---- scoped re-record and the raise-without-touch guard ------------------------------------
BASELINE_REL = "benchmarks/skill-weight-baseline.md"
NUMERIC = HEADER[1:9]  # lines, SKILL.md bytes, eager/reachable bytes, probe bytes, tokens


def raw_rows(text):
    """baseline text -> {skill: (raw stripped line, cells)}; header, rule and junk rows skipped."""
    out = {}
    for ln in text.splitlines():
        st = ln.strip()
        if not st.startswith("|"):
            continue
        cells = [c.strip() for c in st.strip("|").split("|")]
        if cells[0] == "skill" or all(re.fullmatch(r":?-+:?", c) for c in cells) or len(cells) != len(HEADER):
            continue
        out.setdefault(cells[0], (st, cells))
    return out


def touched_files(root, skill, files):
    """The repo-relative paths whose change counts as touching `skill`: each reachable file
    and, for a link (a probe), its real target too."""
    paths = set()
    for f in files:
        rel = os.path.normpath(os.path.join(skill, f))
        paths.add(rel)
        real = os.path.realpath(os.path.join(root, rel))
        paths.add(os.path.relpath(real, os.path.realpath(root)))
    return paths


def skill_touched(root, skill, files, changed):
    return bool(touched_files(root, skill, files) & changed)


def git_diff_context(root, base=None):
    """-> (old_baseline_text|None, changed_paths set, base_rev|None, note). base: a rev; default env
    SKILL_WEIGHT_BASE, else merge-base of HEAD and origin/master, else (HEAD is that merge-base: this IS
    master) the first parent. No git, no base, no parent: (None, set(), None, why) -- the caller says so."""
    def git(*a):
        r = subprocess.run(("git",) + a, cwd=root, capture_output=True, text=True)
        return r.returncode, r.stdout
    base = base or os.environ.get("SKILL_WEIGHT_BASE")
    if not base:
        rc, head = git("rev-parse", "HEAD")
        if rc:
            return None, set(), None, "not a git checkout"
        rc, mb = git("merge-base", "HEAD", "origin/master")
        base = mb.strip() if rc == 0 else None
        if base and base == head.strip():
            rc, par = git("rev-parse", "HEAD^1")
            base = par.strip() if rc == 0 else None
        if not base:
            return None, set(), None, "no origin/master merge-base and no first parent"
    rc, names = git("diff", "--name-only", "--relative", base)
    if rc:
        return None, set(), None, "git diff against %s failed" % base
    rc, old = git("show", "%s:./%s" % (base, BASELINE_REL))
    return (old if rc == 0 else None), set(n for n in names.splitlines() if n), base, ""


def default_select(root, skills=SKILLS, base=None):
    """-> (skills whose reachable files changed vs the base, base rev|None, why-not). A skill with no
    baseline row is always selected: it has nothing to keep."""
    _, changed, base, why = git_diff_context(root, base)
    if base is None:
        return [], None, why
    rows, _, _ = measure(root, skills)
    bp = os.path.join(root, BASELINE_REL)
    old_rows = raw_rows(slurp(bp)) if os.path.exists(bp) else {}
    sel = []
    for s in skills:
        if s not in rows:
            continue
        files = set(rows[s]["reachable"]) | {"SKILL.md"}
        if s in old_rows:
            files |= set(x for x in old_rows[s][1][10].split(", ") if x)
        if s not in old_rows or skill_touched(root, s, files, changed):
            sel.append(s)
    return sel, base, ""


def load_rerecord_waivers(path, today):
    """Live `obligation: skill-weight-rerecord` entries -> {skill: id}. Each needs skill, a non-empty
    reason, a YYYY-MM-DD created and a YYYY-MM-DD expires not before today; anything else excuses nothing."""
    out = {}
    try:
        data = yaml.safe_load(slurp(path)) or {}
        for e in data.get("entries") or []:
            if not isinstance(e, dict) or e.get("obligation") != "skill-weight-rerecord":
                continue
            ex, cr = e.get("expires"), e.get("created")
            ex = ex.date() if isinstance(ex, datetime.datetime) else ex
            cr = cr.date() if isinstance(cr, datetime.datetime) else cr
            if (isinstance(e.get("skill"), str) and str(e.get("reason") or "").strip()
                    and isinstance(cr, datetime.date) and isinstance(ex, datetime.date) and ex >= today):
                out[e["skill"]] = e.get("id")
    except Exception:
        return {}
    return out


def raised_without_touch(root, rows, old_text, new_text, changed, waived, skills):
    """-> [(skill, message)] for each row the diff raised although none of the skill's reachable
    files changed in it (and no live waiver)."""
    old, new, errs = raw_rows(old_text or ""), raw_rows(new_text or ""), []
    for s in skills:
        if s not in old or s not in new or s not in rows or s in waived:
            continue
        up = [(n, int(o), int(c)) for n, o, c in zip(NUMERIC, old[s][1][1:9], new[s][1][1:9])
              if o.isdigit() and c.isdigit() and int(c) > int(o)]
        files = set(rows[s]["reachable"]) | set(rows[s]["eager"]) | set(new[s][1][10].split(", ")) | set(old[s][1][10].split(", "))
        files = {f for f in files if f} | {"SKILL.md"}
        if up and not skill_touched(root, s, files, changed):
            errs.append((s, "baseline row RAISED (%s) in a diff that changes none of its reachable files: a re-record cannot "
                            "raise a skill nobody touched; restore the row, or record a dated `obligation: skill-weight-rerecord` "
                            "waiver (skill, reason, created, expires) in registries/waivers.yaml"
                         % ", ".join("%s %d -> %d" % u for u in up)))
    return errs


def write_baseline(root, rows, path, skills=SKILLS, keep=None):
    """keep: {skill: raw baseline line} -- those rows are copied byte-for-byte, only the others are
    re-rendered from `rows`; the checksum is recomputed over the whole table."""
    tl = table_lines(rows, skills)
    if keep:
        tl = tl[:2] + [keep.get(s_, ln) for s_, ln in zip(skills, tl[2:])]
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp_path = path + ".tmp"
    with open(tmp_path, "w", encoding="utf-8") as f:
        f.write("# Skill weight baseline\n\n"
                "Generated by `_shared/probes/skill-weight.sh --write` (`make skill-weight-baseline`). Do not hand-edit:\n"
                "the last line is a checksum of the table, and `skill-weight.sh` fails when they disagree.\n"
                "EAGER = SKILL.md + the references its opening paragraph orders read first. REACHABLE = SKILL.md + every\n"
                "references/ file it names explicitly. A PROBE (an executable .sh whose real path is in _shared/probes/) is a\n"
                "script the skill RUNS, not reads: it stays in the file lists but its bytes are the `probe bytes` columns,\n"
                "outside `eager bytes` / `reachable bytes`, which are the gated numbers. approx tokens = gated bytes/4. The probe fails when a\n"
                "skill's file list changes in either direction, or when a set's gated bytes exceed its row by more than\n"
                "%d %%. Read the diff of this file as the review of what a skill loads.\n\n" % RATCHET_PCT)
        f.write("\n".join(tl) + "\n\n")
        f.write("checksum: %s\n" % checksum(tl))
    os.replace(tmp_path, path)  # atomic; never rewrites a file in place


def load_baseline(path, skills=SKILLS):
    """-> (rows, errors); rows is None when the file cannot be read."""
    try:
        raw = slurp(path).splitlines()
    except OSError:
        return None, []
    errs, rows, tl, ck = [], {}, [], None
    for ln in raw:
        st = ln.strip()
        if st.startswith("|"):
            tl.append(st)
        m = re.fullmatch(r"checksum:\s*([0-9a-f]{64})", st)
        if m:
            ck = m.group(1)
    if ck is None:
        errs.append("baseline has no `checksum:` line -- re-record with --write")
    elif ck != checksum(tl):
        errs.append("hand-edited baseline: its table does not match its checksum; re-record with --write")
    for st in tl:
        cells = [c.strip() for c in st.strip("|").split("|")]
        if cells[0] == "skill" and cells != HEADER:
            return {}, [FORMAT_ERR]
    for st in tl:
        cells = [c.strip() for c in st.strip("|").split("|")]
        if cells[0] == "skill" or all(re.fullmatch(r":?-+:?", c) for c in cells):
            continue
        if cells[0] not in skills:
            errs.append("baseline has a row for %r, which is not one of the eleven skills" % cells[0])
        elif cells[0] in rows:
            errs.append("baseline has two rows for %s" % cells[0])
        elif len(cells) != len(HEADER) or not all(c.isdigit() for c in cells[1:9]):
            errs.append("baseline row for %s is malformed" % cells[0])
        else:
            rows[cells[0]] = dict(eager_bytes=int(cells[3]), reachable_bytes=int(cells[4]),
                                  eager=[x.strip() for x in cells[9].split(",") if x.strip()],
                                  reachable=[x.strip() for x in cells[10].split(",") if x.strip()])
    return rows, errs


def load_liabilities(path):
    liab, errs, reg_err = {}, [], None
    if not os.path.exists(path):
        return liab, errs, reg_err
    try:
        data = yaml.safe_load(slurp(path)) or {}
        ents = data.get("entries") or []
        if not isinstance(ents, list):
            raise ValueError("`entries:` is not a list")
        for e in ents:
            if not isinstance(e, dict) or e.get("obligation") != "skill-weight":
                continue
            sk, cb, ex = e.get("skill"), e.get("ceiling_bytes"), e.get("expires")
            st = e.get("set", "eager")
            if isinstance(ex, datetime.datetime):
                ex = ex.date()
            if not (isinstance(sk, str) and isinstance(cb, int) and not isinstance(cb, bool)
                    and isinstance(ex, datetime.date) and e.get("owner") and st in SETS):
                raise ValueError("entry %r needs skill, set (eager|reachable), integer ceiling_bytes, owner and a YYYY-MM-DD expires" % (e.get("id"),))
            if (sk, st) in liab:
                errs.append("two liabilities for (%s, %s): %s and %s -- one entry per (skill, set)" % (sk, st, liab[(sk, st)]["id"], e.get("id")))
                continue
            liab[(sk, st)] = dict(ceiling=cb, expires=ex, id=e.get("id"))
    except Exception as exc:  # unparseable registry must not excuse anyone
        reg_err = "%s: %s" % (os.path.basename(path), exc)
    return liab, errs, reg_err


def run(mode, root, baseline_path=None, registry=None, today=None, skills=SKILLS, select=None, diff=None):
    """Pure core: returns (exit_code, stdout_lines, stderr_lines). `today` and `skills` are
    injectable (the selftest uses a small skill set; the CLI always uses the eleven).
    select: write mode only, the skills to re-record (None = all); every other row is kept byte-identical.
    diff: check mode only, (old_baseline_text, changed_paths) of the push; enables the raise-without-touch guard."""
    baseline_path = baseline_path or os.path.join(root, "benchmarks", "skill-weight-baseline.md")
    registry = registry or os.path.join(root, "registries", "waivers.yaml")
    fails = 0
    out, err = [], []

    def fail(name, msg):
        nonlocal fails
        out.append("  FAIL  %-16s %s" % (name, msg))
        fails += 1

    rows, problems, found = measure(root, skills)
    if found == 0:
        err.append("skill-weight: FAIL -- no SKILL.md found under %s; nothing checked is not a pass" % root)
        return 2, out, err

    if mode == "write":
        chosen = list(skills) if select is None else [s for s in skills if s in select]
        unknown = [s for s in (select or []) if s not in skills]
        if unknown:
            err.append("skill-weight: unknown skill(s) to re-record: %s" % ", ".join(unknown))
            return 2, out, err
        keep = None
        if select is not None:
            ex = raw_rows(slurp(baseline_path)) if os.path.exists(baseline_path) else {}
            ok_fmt = os.path.exists(baseline_path) and FORMAT_ERR not in load_baseline(baseline_path, skills)[1]
            keep = {s: ex[s][0] for s in skills if s not in chosen and s in ex} if ok_fmt else {}
            chosen = [s for s in skills if s in chosen or s not in keep]  # a skill with no kept row must be recorded
        bad = [s for s in chosen if problems[s] and not (len(problems[s]) == 1 and "SKILL.md is" in problems[s][0])]
        if bad or any(s not in rows for s in chosen):
            for s in chosen:
                for m in problems[s]:
                    fail(s, m)
            err.append("skill-weight: refusing to record a baseline from a measurement that failed")
            return 1, out, err
        write_baseline(root, rows, baseline_path, skills, keep)
        out.append("skill-weight: baseline recorded -- %s (%d of %d skills: %s)"
                   % (os.path.relpath(baseline_path, root), len(chosen), len(skills), ", ".join(chosen)))
        return 0, out, err

    base, base_errs = load_baseline(baseline_path, skills)
    liab, liab_errs, reg_err = load_liabilities(registry)
    today = today or datetime.datetime.now(datetime.timezone.utc).date()
    fmt_bad = FORMAT_ERR in base_errs
    notes, over_live, totals = [], 0, {"eager": 0, "reachable": 0}
    ptotals = {"eager": 0, "reachable": 0}
    for s in skills:
        if s not in rows:
            continue
        r = rows[s]
        for st in SETS:
            b, lst = r[st + "_bytes"], r[st]
            totals[st] += b
            ptotals[st] += r[st + "_probes"]
            if fmt_bad:
                pass  # one line says it all; per-skill "absent"/"malformed" lines would bury it
            elif base is None:
                if st == "eager":
                    problems[s].append("no readable benchmarks/skill-weight-baseline.md -- run `make skill-weight-baseline`")
            elif s not in base:
                if st == "eager":
                    problems[s].append("absent from benchmarks/skill-weight-baseline.md -- run `make skill-weight-baseline`")
            else:
                was = base[s][st]
                added, gone = sorted(set(lst) - set(was)), sorted(set(was) - set(lst))
                if added or gone:
                    problems[s].append("%s file list changed (%s%s%s): %s"
                                       % (st.upper(), "ADDED " + ", ".join(added) if added else "",
                                          "; " if added and gone else "", "REMOVED " + ", ".join(gone) if gone else "", RERECORD))
                bb = base[s][st + "_bytes"]
                if b * 100 > bb * (100 + RATCHET_PCT):
                    problems[s].append("%s set grew to %d bytes from baseline %d (+%.1f %%, limit +%d %%): the weight this skill loads went up"
                                       % (st.upper(), b, bb, 100.0 * (b - bb) / bb, RATCHET_PCT))
                elif b < bb and not (added or gone):
                    notes.append("note: %s %s set is %d bytes below its baseline; `make skill-weight-baseline` can re-record it lower" % (s, st, bb - b))
            ceil, l = CEILINGS[st], liab.get((s, st))
            if b > ceil:
                if reg_err:
                    problems[s].append("%s set over the %d-byte ceiling and the liability registry is unreadable (%s)" % (st.upper(), ceil, reg_err))
                elif l is None:
                    problems[s].append("%s set %d bytes is over the %d-byte ceiling with no live `set: %s` liability in registries/waivers.yaml" % (st.upper(), b, ceil, st))
                elif l["expires"] < today:
                    problems[s].append("%s set %d bytes is over the ceiling and its liability %s EXPIRED %s -- it excuses nothing now" % (st.upper(), b, l["id"], l["expires"]))
                elif b > l["ceiling"]:
                    problems[s].append("%s set %d bytes exceeds its liability's ceiling_bytes %d: the liability excuses the ceiling, not growth" % (st.upper(), b, l["ceiling"]))
                else:
                    over_live += 1
            elif l is not None:
                problems[s].append("stale liability %s: %s set %d bytes is under the %d-byte ceiling -- remove the liability" % (l["id"], st.upper(), b, ceil))
    for (sk, st), l in liab.items():
        if sk not in skills:
            fail(sk, "liability %s names a skill that is not one of the eleven -- remove the liability" % l["id"])
    for m in liab_errs:
        fail("registry", m)
    if reg_err:
        fail("registry", "registries/waivers.yaml does not parse as skill-weight liabilities (%s)" % reg_err)
    for m in base_errs:
        fail("baseline", m)
    if diff is not None:
        old_text, changed = diff
        waived = load_rerecord_waivers(registry, today) if os.path.exists(registry) else {}
        try:
            new_text = slurp(baseline_path)
        except OSError:
            new_text = ""
        for sk_, m in raised_without_touch(root, rows, old_text, new_text, changed, waived, skills):
            problems[sk_].append(m)
    for s in skills:
        if problems[s]:
            for m in problems[s]:
                fail(s, m)
        else:
            r = rows[s]
            out.append("  ok    %-16s %3d lines, eager %d file(s) %d bytes (~%d tok) (+ probes %d not gated), reachable %d file(s) %d bytes (~%d tok) (+ probes %d not gated)"
                  % (s, r["lines"], len(r["eager"]), r["eager_bytes"], tokens(r["eager_bytes"]), r["eager_probes"],
                     len(r["reachable"]), r["reachable_bytes"], tokens(r["reachable_bytes"]), r["reachable_probes"])
                  + (" (+ on-demand %d not gated)" % r["ondemand"] if r["ondemand"] else ""))
    for s in skills:
        if s in rows:
            notes.extend(rows[s]["notes"])
    for n in notes:
        out.append("  " + n)
    if fails:
        err.append("skill-weight: %d failure(s) across %d skill(s)" % (fails, found))
        return 1, out, err
    out.append("skill-weight: ok -- %d skill(s), eager total %d bytes (~%d tokens) (+ probes %d not gated), reachable total %d bytes (~%d tokens) (+ probes %d not gated), %d set(s) over ceiling under live liability"
          % (found, totals["eager"], tokens(totals["eager"]), ptotals["eager"], totals["reachable"],
             tokens(totals["reachable"]), ptotals["reachable"], over_live))
    return 0, out, err


def main():
    mode, root, extra = sys.argv[1], sys.argv[2], sys.argv[3:]
    select = diff = None
    out_pre = []
    if mode == "write":
        if extra[:1] == ["--all"]:
            select = None
        elif extra[:1] == ["--skill"] and len(extra) == 2:
            select = [x for x in extra[1].replace(",", " ").split() if x]
        else:
            select, base, why = default_select(root)
            if base is None and why == "not a git checkout":
                select = None  # an installed copy or a fixture has no history to scope by: record every row
                print("skill-weight: note -- not a git checkout, so no scope can be derived; recording ALL skills", file=sys.stderr)
            elif base is None:
                print("skill-weight: FAIL -- cannot tell which skills changed (%s); name them with --skill a,b or use --all" % why, file=sys.stderr)
                return 2
            if base is not None and not select:
                print("skill-weight: nothing to re-record -- no skill's reachable files changed vs %s" % base[:12])
                return 0
    elif mode == "check":
        old, changed, base, why = git_diff_context(root)
        if base is None:
            out_pre.append("  note: raise-without-touch guard NOT run (%s)" % why)
        else:
            diff = (old, changed)
    rc, out, err = run(mode, root, select=select, diff=diff)
    out = out_pre + out
    for ln in out:
        print(ln)
    for ln in err:
        print(ln, file=sys.stderr)
    return rc


if __name__ == "__main__":
    sys.exit(main())
