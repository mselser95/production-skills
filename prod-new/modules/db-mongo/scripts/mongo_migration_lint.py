#!/usr/bin/env python3
# mongo_migration_lint.py - a TOKEN lint of MongoDB migration scripts (mongosh JavaScript) for the operations that block, destroy or silently weaken.
#
#   python3 -B -I mongo_migration_lint.py [--allow-empty] [--declared INDEXES.json]... DIR_OR_FILE [DIR_OR_FILE ...]
#
# Scans every *.js file under each DIR (recursive) and each FILE. The file is TOKENISED first (// and /* */ comments, '...' "..." and template strings with their
# `${ ... }` expressions read as code, regular-expression literals, numbers, punctuation): a rule never fires on, and is never satisfied by, text in a comment or a
# string, and a call inside a template's `${...}` is seen. Then every call `name(...)` is read with its argument tokens and judged.
#
# ZERO FILES SCANNED IS A FAILURE (exit 1), never a pass; `--allow-empty` says so on stdout.
# `--declared FILE` (repeatable) is a declarative index list (the module's indexes/<collection>.json: [{collection, name, key}]): dropping an index it still declares is a finding.
#
# Rules (each finding: `FAIL <RULE> file:line: reason`; exit 1 if any). Observed on the pinned MongoDB 8.0.34 unless marked documented:
#   BACKGROUND-OPTION (WARNING)  `background` in createIndex/createIndexes options: printed as WARN, never failing. Accepted and written into the index spec, with no effect on how the build runs (documented: one build path since 4.2)
#   DROP-INDEX-DECLARED      dropIndex(name | key) of an index the declared list still carries (the explain gate's queries need it: without it they scan the collection)
#   DROP-ALL-INDEXES         dropIndexes() / dropIndexes("*"): every secondary index at once
#   COLLMOD-VALIDATOR-NO-STAGING   collMod with a validator and neither validationAction "warn" nor validationLevel "moderate": it enforces at once; documents that already break it
#                            stay (readable) but every later update of them fails (seen, error 121)
#   UPDATE-MANY-UNBOUNDED    updateMany / deleteMany / remove / update{multi} with an empty filter {} (or none): every document in one operation
#   RENAME-COLLECTION        renameCollection (method or command): the old name stops existing for every running client
#   DROP-DATABASE            dropDatabase
#   DROP-COLLECTION          <collection>.drop(), runCommand({drop: ...}): data loss
#   ROLE-USER-CHANGE         createUser/updateUser/dropUser/grant*/revoke*/createRole/updateRole/dropRole/changeUserPassword (method or command): accounts belong to bootstrap/10-roles.js
#   WRITE-WITHOUT-CONCERN    insert/update/replace/delete/bulkWrite/findOneAnd* without a `writeConcern` option: the deployment default decides, and it depends on the topology (documented)
#   WRITE-CONCERN-WEAK       writeConcern with w 0 or 1: an acknowledged write that a failover can roll back
#   SERVER-ADMIN             adminCommand/runCommand with setParameter, shutdown, replSetReconfig, replSetStepDown, setFeatureCompatibilityVersion, fsync, killOp, ...
#   CONVERT-TO-CAPPED / REINDEX / UNIQUE-INDEX-ON-EXISTING   convertToCapped (deletes documents past the cap), reIndex (rebuilds and blocks), a literal `unique: true` build (fails on the first duplicate after a full scan)
#   AGG-WRITE-STAGE         an aggregation with $out (REPLACES the target collection) or $merge (writes into it)
#   WRITE-CONCERN-NO-TIMEOUT writeConcern w:"majority" without wtimeout: waits for the majority without bound when a member is down (documented)
#   UNRECOGNISED-OPERATION  a method called on the database handle (or an alias of it) or a command the lint does not know: closed world, refused until acknowledged
#   SERVER-JS                eval(), Function(), $where, $function, $accumulator, mapReduce: JavaScript executed by the server (or by the script from a string)
# Suppression: `// ddl-lint: allow <rule> <reason of 10+ characters>` silences ONE rule on ONE statement: the one with code on the comment's own line (the last statement ending there), or the next statement after an own-line
# comment. Every suppression that silenced something is printed (`SUPPRESSED ...`) and counted in the last line; one that silences nothing is a finding (UNUSED-SUPPRESSION). The reason is mandatory:
# one without it is itself a finding (NO-REASON) and suppresses nothing; an unknown rule name is a finding (UNKNOWN-RULE).
#
# WHAT IT CANNOT SEE: values held in variables or spreads (`{ collMod: c, ...opts }` has no literal validator, so no finding: the module's own gate checks the declarative schema files);
# calls built dynamically (`db[name]()`), `load()`ed files, code behind `eval`, a collection that is empty or small, the real topology (an arbiter changes the default write concern).
# Exit: 0 clean / 1 findings or nothing scanned / 2 usage, unreadable file, python3 missing.
import json, os, re, sys

RULES = ("BACKGROUND-OPTION", "DROP-INDEX-DECLARED", "DROP-ALL-INDEXES", "COLLMOD-VALIDATOR-NO-STAGING", "UPDATE-MANY-UNBOUNDED", "RENAME-COLLECTION",
         "DROP-DATABASE", "DROP-COLLECTION", "ROLE-USER-CHANGE", "WRITE-WITHOUT-CONCERN", "WRITE-CONCERN-WEAK", "SERVER-ADMIN", "SERVER-JS",
         "CONVERT-TO-CAPPED", "AGG-WRITE-STAGE", "REINDEX", "UNIQUE-INDEX-ON-EXISTING", "WRITE-CONCERN-NO-TIMEOUT", "UNRECOGNISED-OPERATION", "IDENT-ESCAPE", "AMBIGUOUS-SYNTAX", "FORBIDDEN-IDENTIFIER", "HANDLE-AS-VALUE", "COMPUTED-MEMBER", "OPTIONAL-CHAIN", "CALL-APPLY-BIND",
         "TEMPLATE-SUBSTITUTION", "ROOT-IDENTIFIER", "DYNAMIC-COMMAND", "BULKWRITE-UNRESOLVED")
MIN_REASON = 10
SUPP = []   # (rule, path, line, reason) of every suppression that silenced a finding
WARNINGS = ("BACKGROUND-OPTION",)   # printed as WARN, never failing
SAFE_METHODS = {"find", "findOne", "countDocuments", "estimatedDocumentCount", "count", "distinct", "aggregate", "getIndexes", "getCollectionInfos", "getCollectionNames",
                "getSiblingDB", "getCollection", "getDB", "createCollection", "stats", "isCapped", "explain", "hello", "version", "getName", "hideIndex", "unhideIndex",
                "toArray", "forEach", "itcount", "hasNext", "next", "sort", "limit", "skip", "length", "map", "filter", "print", "printjson", "sleep", "getMongo",
                "auth", "runCommand", "adminCommand", "createIndex", "createIndexes", "dropIndex", "dropIndexes", "drop", "dropDatabase", "renameCollection", "convertToCapped", "reIndex"}
COMMAND_SAFE = {"find", "aggregate", "count", "distinct", "ping", "hello", "isMaster", "buildInfo", "listIndexes", "listCollections", "listDatabases", "collStats", "dbStats",
                "serverStatus", "getParameter", "create", "hostInfo", "connectionStatus", "explain"}
COMMAND_HANDLED = {"createIndexes", "collMod", "drop", "dropDatabase", "dropIndexes", "renameCollection", "convertToCapped", "reIndex", "insert", "update", "delete", "findAndModify"}
ALLOW = re.compile(r"ddl-lint:\s*allow\b\s*(\S*)\s*(.*)$", re.I)
ROLE_FNS = {"createUser", "updateUser", "dropUser", "dropAllUsersFromDatabase", "grantRolesToUser", "revokeRolesFromUser", "changeUserPassword", "createRole",
            "updateRole", "dropRole", "dropAllRolesFromDatabase", "grantPrivilegesToRole", "revokePrivilegesFromRole", "grantRolesToRole", "revokeRolesFromRole"}
WRITE_FNS = {"insertOne", "insertMany", "updateOne", "updateMany", "replaceOne", "deleteOne", "deleteMany", "bulkWrite", "findOneAndUpdate", "findOneAndReplace",
             "findOneAndDelete", "findAndModify", "remove", "update", "save", "insert"}
ADMIN_CMDS = {"setParameter", "shutdown", "replSetReconfig", "replSetStepDown", "setFeatureCompatibilityVersion", "fsync", "killOp", "killAllSessions", "setClusterParameter",
              "setDefaultRWConcern", "replSetInitiate", "replSetFreeze", "compact"}
SERVER_JS_FNS = {"eval", "Function", "mapReduce", "load"}
SERVER_JS_KEYS = {"$where", "$function", "$accumulator"}
REGEX_OR_CONTEXTUAL = {"return", "typeof", "instanceof", "in", "of", "new", "delete", "void", "throw", "case", "do", "else", "yield", "await", "async", "let", "static", "get", "set"}
PUNCT_BEFORE_REGEX = set("(,=:[!&|?{};+-*%<>~^") | {"return", "typeof", "case", "in", "of", "void", "delete", "throw", "else", "do"}


class Tok:
    __slots__ = ("kind", "text", "line", "ctrl")

    def __init__(self, kind, text, line, ctrl=False):
        self.kind, self.text, self.line, self.ctrl = kind, text, line, ctrl


def tokenize(raw, comments, line0=1, i0=0, stop_at_brace=False):
    """-> (tokens, index after). comments gets (line, text, code_before_on_line). A template's ${...} is tokenised in place."""
    toks, i, n, line = [], i0, len(raw), line0
    depth = 0
    code_on_line = False
    pstack = []
    while i < n:
        c = raw[i]
        if c == "\n":
            line += 1; code_on_line = False; i += 1; continue
        if c in " \t\r\f\v":
            i += 1; continue
        if raw.startswith("//", i):
            j = raw.find("\n", i); j = n if j < 0 else j
            comments.append((line, raw[i:j], code_on_line)); i = j; continue
        if raw.startswith("/*", i):
            j = raw.find("*/", i + 2); j = n if j < 0 else j + 2
            comments.append((line, raw[i:j], code_on_line)); line += raw.count("\n", i, j); i = j; continue
        if c in "'\"":
            j = i + 1; buf = []
            while j < n and raw[j] != c and raw[j] != "\n":
                if raw[j] == "\\" and j + 1 < n:
                    buf.append(raw[j + 1]); j += 2; continue
                buf.append(raw[j]); j += 1
            toks.append(Tok("str", "".join(buf), line)); code_on_line = True; i = j + 1; continue
        if c == "`":
            if i > i0 and re.match(r"[\w$)\]]", raw[i - 1]):
                toks.append(Tok("tmpl", "tagged", line))   # a tagged template runs a function on the text: refused by the closed-world pass
            j = i + 1; buf = []; start_line = line
            while j < n and raw[j] != "`":
                if raw[j] == "\\" and j + 1 < n:
                    buf.append(raw[j + 1]); j += 2; continue
                if raw.startswith("${", j):
                    toks.append(Tok("tmpl", "${", line))   # a substitution is code the lint reads (below) AND something the closed-world pass refuses
                    sub, j2 = tokenize(raw, comments, line, j + 2, True)
                    toks.append(Tok("punct", "(", line)); toks.extend(sub); toks.append(Tok("punct", ")", line))
                    line += raw.count("\n", j, j2); j = j2; continue
                if raw[j] == "\n": line += 1
                buf.append(raw[j]); j += 1
            toks.append(Tok("str", "".join(buf), start_line)); code_on_line = True; i = j + 1; continue
        if c == "/":
            # `/` is a division only where JavaScript's grammar makes that certain from the previous token; everywhere else it may start a regular expression, and a regex
            # LITERAL is refused outright (guessing hides the rest of a line): after a number/string/identifier (not a keyword or contextual word), `]`, and a `)` that does not close an
            # if/while/for/with head, it is a division; after `++`/`--`, `}`, an operator, `(`, `,`, `=`, a keyword or at the start, it is AMBIGUOUS-SYNTAX (refused)
            prev = toks[-1] if toks else None
            division = False   # (after `++` / `--` the previous token is a `+` / `-`, which is not on the division list below: refused)
            if prev is not None:
                if prev.kind in ("num", "str"): division = True
                elif prev.kind == "ident": division = prev.text not in REGEX_OR_CONTEXTUAL
                elif prev.kind == "punct": division = prev.text == "]" or (prev.text == ")" and not prev.ctrl)
            if not division:
                toks.append(Tok("ambig", "/", line))
        m = re.match(r"[A-Za-z_$][\w$]*", raw[i:i + 200])
        if m:
            toks.append(Tok("ident", m.group(0), line)); code_on_line = True; i += m.end(); continue
        m = re.match(r"\d[\w.]*", raw[i:i + 60])
        if m:
            toks.append(Tok("num", m.group(0), line)); code_on_line = True; i += m.end(); continue
        if stop_at_brace:
            if c == "{": depth += 1
            elif c == "}":
                if depth == 0:
                    return toks, i + 1
                depth -= 1
        if c == "(":
            pstack.append(bool(toks) and toks[-1].kind == "ident" and toks[-1].text in ("if", "while", "for", "with"))
        elif c == ")":
            toks.append(Tok("punct", c, line, pstack.pop() if pstack else False)); code_on_line = True; i += 1; continue
        toks.append(Tok("punct", c, line)); code_on_line = True; i += 1
    return toks, i


def normalise_brackets(toks):
    """obj["name"] with a literal identifier-like string -> obj.name (so db["items"]["drop"]() is the call drop())"""
    out, k = [], 0
    while k < len(toks):
        t = toks[k]
        if (t.kind == "punct" and t.text == "[" and k + 2 < len(toks) and toks[k + 1].kind == "str" and re.fullmatch(r"[A-Za-z_$][\w$]*", toks[k + 1].text or "")
                and toks[k + 2].kind == "punct" and toks[k + 2].text == "]" and out and (out[-1].kind == "ident" or (out[-1].kind == "punct" and out[-1].text in ")]"))):
            out.append(Tok("punct", ".", t.line)); out.append(Tok("ident", toks[k + 1].text, t.line)); k += 3; continue
        out.append(t); k += 1
    return out


def match_paren(toks, i):
    """index of the ')' closing the '(' at toks[i]"""
    d = 0
    for j in range(i, len(toks)):
        t = toks[j]
        if t.kind == "punct":
            if t.text in "([{": d += 1
            elif t.text in ")]}":
                d -= 1
                if d == 0: return j
    return -1


def split_args(args):
    parts, d, cur = [], 0, []
    for t in args:
        if t.kind == "punct" and t.text in "([{": d += 1
        elif t.kind == "punct" and t.text in ")]}": d -= 1
        if d == 0 and t.kind == "punct" and t.text == ",":
            parts.append(cur); cur = []
        else:
            cur.append(t)
    if cur or parts: parts.append(cur)
    return parts


def keys_of(toks, max_depth=None):
    """-> [(key, depth, index)] for `key :` pairs (ident or string key after `{` or `,`)"""
    out, d = [], 0
    for i, t in enumerate(toks):
        if t.kind == "punct" and t.text in "([{": d += 1
        elif t.kind == "punct" and t.text in ")]}": d -= 1
        if t.kind in ("ident", "str") and i + 1 < len(toks) and toks[i + 1].kind == "punct" and toks[i + 1].text == ":" and i > 0 \
                and toks[i - 1].kind == "punct" and toks[i - 1].text in "{,":
            if max_depth is None or d <= max_depth: out.append((t.text, d, i))
    return out


def value_after(toks, idx):
    """the tokens of the value of the key at idx (up to the next top-level comma or closing brace)"""
    j, d, out = idx + 2, 0, []
    while j < len(toks):
        t = toks[j]
        if t.kind == "punct" and t.text in "([{": d += 1
        elif t.kind == "punct" and t.text in ")]}":
            if d == 0: break
            d -= 1
        if d == 0 and t.kind == "punct" and t.text == ",": break
        out.append(t); j += 1
    return out


def key_doc(toks):
    """a key-pattern object literal -> tuple of (field, dir) or None"""
    if not toks or toks[0].text != "{" or toks[-1].text != "}": return None
    pairs, i = [], 1
    while i < len(toks) - 1:
        if toks[i].kind in ("ident", "str") and toks[i + 1].text == ":":
            j = i + 2; neg = ""
            if toks[j].text == "-": neg = "-"; j += 1
            if toks[j].kind in ("num", "str"):
                pairs.append((toks[i].text, neg + toks[j].text)); i = j + 1
                if i < len(toks) - 1 and toks[i].text == ",": i += 1
                continue
        return None
    return tuple(pairs)


# ---- the closed world (a script is judged only where the lint can read what runs) ----
FORBIDDEN_IDENTS = {"eval", "Function", "load", "require", "import", "process", "globalThis", "global", "this", "Reflect", "Proxy", "constructor", "__proto__", "prototype",
                    "arguments", "module", "exports", "with", "setTimeout", "setInterval", "Object"}
KEYWORD_HEADS = {"if", "for", "while", "switch", "catch", "function", "return", "typeof", "else", "do", "in", "of", "new", "delete", "void", "throw", "case", "await", "yield",
                 "class", "super", "async", "let", "const", "var"}
FREE_ALLOW = {"print", "printjson", "sleep", "ObjectId", "ISODate", "NumberLong", "NumberInt", "NumberDecimal", "UUID", "BinData", "Timestamp", "MinKey", "MaxKey",
              "Date", "parseInt", "parseFloat", "isNaN", "Number", "String", "Boolean", "Array", "Error"}
NEW_ALLOW = {"Date", "ObjectId", "Timestamp", "UUID", "BinData", "Error"}
HANDLE_MAKERS = {"getSiblingDB", "getCollection", "getDB"}


def chain_from(toks, k):
    """the member chain `root . a . b(...) . c ...` starting at toks[k] -> ([(name, call_args_tokens | None, index)], index after the chain)"""
    els, j = [], k + 1
    while j + 1 < len(toks) and toks[j].text == "." and toks[j + 1].kind == "ident":
        nm = toks[j + 1].text
        if j + 2 < len(toks) and toks[j + 2].text == "(":
            cl = match_paren(toks, j + 2)
            if cl < 0: break
            els.append((nm, toks[j + 3:cl], j + 1)); j = cl + 1
        else:
            els.append((nm, None, j + 1)); j += 2
    return els, j


JS_KEYWORDS = {"if", "else", "for", "while", "do", "switch", "case", "break", "continue", "return", "function", "const", "let", "var", "new", "typeof", "instanceof", "in", "of",
               "delete", "void", "throw", "try", "catch", "finally", "class", "extends", "super", "true", "false", "null", "undefined", "NaN", "Infinity", "async", "await", "yield",
               "default", "static", "get", "set", "debugger"}
GLOBAL_ROOTS = {"JSON", "Math", "Number", "String", "Boolean", "Array", "Date"}   # plus FREE_ALLOW and the handle roots
INJECTED_ROOTS = {"DECLARED"}   # handed to a migration by bootstrap/migrate.js: the declarative schemas/ and indexes/ as data
UNSUPPRESSIBLE = {"FORBIDDEN-IDENTIFIER", "HANDLE-AS-VALUE", "COMPUTED-MEMBER", "OPTIONAL-CHAIN", "CALL-APPLY-BIND", "TEMPLATE-SUBSTITUTION", "ROOT-IDENTIFIER", "DYNAMIC-COMMAND",
                  "AMBIGUOUS-SYNTAX", "IDENT-ESCAPE", "SERVER-JS"}   # anything that could execute code, hide code, or reach outside the database


def declared_names(toks):
    """-> (names, binding token indexes): const/let/var bindings (simple and destructuring, defaults skipped), function and arrow parameters, catch parameters"""
    n, names, bind = len(toks), set(), set()

    def pattern(k):
        """collect binding idents of the pattern starting at toks[k] (an ident, `{` or `[`); returns index after it"""
        if toks[k].kind == "ident":
            names.add(toks[k].text); bind.add(k); return k + 1
        if toks[k].text in "{[":
            cl = match_paren(toks, k)
            if cl < 0: return k + 1
            d, m, skip = 0, k + 1, False
            while m < cl:
                t = toks[m]
                if t.kind == "punct" and t.text in "([{": d += 1
                elif t.kind == "punct" and t.text in ")]}": d -= 1
                if t.kind == "punct" and t.text == "," and d == 0: skip = False
                elif t.kind == "punct" and t.text == "=" and d == 0: skip = True
                elif t.kind == "ident" and not skip and not (m + 1 < n and toks[m + 1].text == ":") and t.text not in JS_KEYWORDS:
                    names.add(t.text); bind.add(m)
                m += 1
            return cl + 1
        return k + 1
    for k, t in enumerate(toks):
        if t.kind == "ident" and t.text in ("const", "let", "var") and k + 1 < n:
            m = pattern(k + 1)
            while m < n and toks[m].text == ",":   # const a = 1, b = 2
                d = 0
                while m < n and not (toks[m].text == "," and d == 0 and False): break
                break
        if t.kind == "ident" and t.text == "function":
            m = k + 1
            if m < n and toks[m].kind == "ident": names.add(toks[m].text); bind.add(m); m += 1
            if m < n and toks[m].text == "(":
                cl = match_paren(toks, m)
                mm = m + 1
                while mm < cl and cl > 0:
                    mm = pattern(mm)
                    while mm < cl and toks[mm].text != ",": mm += 1
                    mm += 1
        if t.kind == "ident" and t.text == "catch" and k + 2 < n and toks[k + 1].text == "(":
            pattern(k + 2)
        if t.kind == "punct" and t.text == "=" and k + 1 < n and toks[k + 1].text == ">":   # arrow: params are the ident before, or the ( ... ) before
            if k > 0 and toks[k - 1].kind == "ident":
                names.add(toks[k - 1].text); bind.add(k - 1)
            elif k > 0 and toks[k - 1].text == ")":
                d, m = 0, k - 1
                while m >= 0:
                    if toks[m].text == ")": d += 1
                    elif toks[m].text == "(":
                        d -= 1
                        if d == 0: break
                    m -= 1
                mm = m + 1
                while 0 <= m < mm < k - 1:
                    mm = pattern(mm)
                    while mm < k - 1 and toks[mm].text != ",": mm += 1
                    mm += 1
    return names, bind


def closed_world(toks, add, known_ops):
    """add(token index, rule id, message)"""
    n = len(toks)
    roots, decl = {"db"}, set()
    names, bind = declared_names(toks)
    for k in range(n - 3):   # `const NAME = db.getSiblingDB("lit")` / `... .getCollection("lit")`: NAME is another root, bound by the same rules
        if toks[k].kind == "ident" and toks[k].text == "const" and toks[k + 1].kind == "ident" and toks[k + 2].text == "=" and toks[k + 3].kind == "ident" and toks[k + 3].text in roots:
            els, end = chain_from(toks, k + 3)
            calls = [e for e in els if e[1] is not None]
            if els and els[-1][1] is not None and els[-1][0] in HANDLE_MAKERS and all(e[1] is not None for e in els) and all(len(e[1]) == 1 and e[1][0].kind == "str" for e in calls if e[0] in HANDLE_MAKERS):
                roots.add(toks[k + 1].text); decl.add(k + 1)
    allowed_roots = FREE_ALLOW | GLOBAL_ROOTS | INJECTED_ROOTS | JS_KEYWORDS | names
    for k, t in enumerate(toks):
        prev = toks[k - 1] if k else None
        spread = prev is not None and prev.text == "." and k >= 3 and toks[k - 2].text == "." and toks[k - 3].text == "."
        member = prev is not None and prev.text == "." and not spread
        if t.kind == "tmpl":
            add(k, "TEMPLATE-SUBSTITUTION", "a template literal with a ${...} substitution or a tag: the text is built at run time, the lint does not follow it")
        if t.kind == "punct" and t.text == "?" and k + 1 < n and toks[k + 1].kind == "punct" and toks[k + 1].text == ".":
            add(k, "OPTIONAL-CHAIN", "optional chaining (`?.`): a chain the lint cannot follow call by call")
        if t.kind == "ident":
            if t.text in FORBIDDEN_IDENTS:
                add(k, "FORBIDDEN-IDENTIFIER", "`%s`: it can reach any operation (or other code) without naming it; refused wherever it appears" % t.text)
            if k + 1 < n and toks[k + 1].text == "(" and not member:
                if t.text not in KEYWORD_HEADS and t.text not in FREE_ALLOW and t.text not in roots and t.text not in FORBIDDEN_IDENTS and not (prev is not None and prev.text == "function"):
                    add(k, "UNRECOGNISED-OPERATION", "a call of %s(): a free function the lint does not know (the allowed ones: %s)" % (t.text, ", ".join(sorted(FREE_ALLOW))))
            if prev is not None and prev.text == "new" and t.text not in NEW_ALLOW and t.text not in FORBIDDEN_IDENTS:
                add(k, "UNRECOGNISED-OPERATION", "new %s: a constructor the lint does not know (the allowed ones: %s)" % (t.text, ", ".join(sorted(NEW_ALLOW))))
            if member and t.text in ("call", "apply", "bind"):
                add(k, "CALL-APPLY-BIND", ".%s(): calls a function through another, so what is called is not written down" % t.text)
            # a ROOT identifier: not a property, not an object key, not a binding, not a keyword: it must be one of the allowed ones (enumerated, never the bad ones)
            is_key = prev is not None and prev.text in "{," and k + 1 < n and toks[k + 1].text == ":"
            if not member and not is_key and k not in bind and k not in decl and t.text not in allowed_roots and t.text not in roots and t.text not in FORBIDDEN_IDENTS:
                add(k, "ROOT-IDENTIFIER", "`%s` is not an identifier a migration may start an expression with (the database handle, the free functions %s, the injected %s, and the script's own bindings): refused, not enumerated" % (t.text, "/".join(sorted(FREE_ALLOW)), "/".join(sorted(INJECTED_ROOTS))))
        if t.kind == "punct" and t.text == "[" and prev is not None:
            mem = (prev.kind == "ident" and prev.text not in KEYWORD_HEADS) or prev.kind == "str" or (prev.kind == "punct" and prev.text in ")]")
            if mem:
                cl = match_paren(toks, k)
                inner = toks[k + 1:cl] if cl > 0 else []
                if not (len(inner) == 1 and inner[0].kind in ("num", "str")):
                    add(k, "COMPUTED-MEMBER", "a computed member access x[expr]: only a literal number or string may index (the name decides which operation runs)")
        if t.kind == "ident" and t.text in roots and k not in decl and not member:
            if k + 1 >= n or toks[k + 1].text != ".":
                add(k, "HANDLE-AS-VALUE", "the database handle `%s` used as a value (assigned, passed, returned, spread, destructured, parenthesised): it may only start a direct call chain" % t.text)
                continue
            els, end = chain_from(toks, k)
            calls = [e for e in els if e[1] is not None]
            if not calls:
                add(k, "HANDLE-AS-VALUE", "`%s.%s` read without a call: a handle's member may only be called" % (t.text, els[0][0] if els else "?"))
            for nm, args, ix in calls:
                if nm in HANDLE_MAKERS and not (len(args) == 1 and args[0].kind == "str"):
                    add(ix, "HANDLE-AS-VALUE", "%s() with a name that is not a string literal: the lint cannot tell which database or collection" % nm)
            if calls and calls[-1][0] in HANDLE_MAKERS and not (k > 0 and toks[k - 1].text == "="):
                add(k, "HANDLE-AS-VALUE", "a chain that ends in a handle (%s(...)) is neither called nor bound by `const NAME = ...`" % calls[-1][0])


def is_empty_filter(first):
    """no filter, `{}`, or one that is true for every document (`{ _id: { $exists: true } }`, `{ _id: { $ne: null } }`, `{ $expr: true }`)"""
    compact = "".join(("%s" % (x.text if x.kind != "str" else '"s"')) for x in first)
    return (not first) or (len(first) == 2 and first[0].text == "{" and first[1].text == "}") or bool(re.fullmatch(
        r"\{(?:\"?[\w.$]+\"?:\{\$(?:exists:true|ne:null|gte?:MinKey\(\)|type:\"?\w+\"?)\},?)+\}|\{\$expr:true\}", compact.replace('"s"', "s")))


def lint_file(path, raw, declared, out):
    comments = []
    toks, _ = tokenize(raw, comments)
    toks = normalise_brackets(toks)
    found = []   # (rule, line, statement id, reason)

    def stmt_start(i):
        j = i
        while j > 0:
            p = toks[j - 1]
            if p.kind == "punct" and p.text in ";{}": break
            j -= 1
        return j

    def add(rule, i, reason):
        found.append((rule, toks[i].line, stmt_start(i), reason))

    # aliases of the database handle: `const appdb = db.getSiblingDB("app")`, `const items = appdb.items`
    aliases = {"db"}
    for k in range(len(toks) - 3):
        if toks[k].kind == "ident" and toks[k].text in ("const", "let", "var") and toks[k + 1].kind == "ident" and toks[k + 2].text == "=" and toks[k + 3].kind == "ident" and toks[k + 3].text in aliases:
            j, ok = k + 4, True
            while j < len(toks) and toks[j].text not in (";",) and toks[j].line == toks[k + 3].line:
                if toks[j].text == "." and j + 1 < len(toks) and toks[j + 1].kind == "ident":
                    if j + 2 < len(toks) and toks[j + 2].text == "(":
                        if toks[j + 1].text not in ("getSiblingDB", "getCollection", "getDB"): ok = False; break
                        j = match_paren(toks, j + 2) + 1; continue
                    j += 2; continue
                break
            if ok: aliases.add(toks[k + 1].text)
    for k, t in enumerate(toks):
        if t.kind == "ambig":
            add("AMBIGUOUS-SYNTAX", k, "a `/` whose meaning (division or a regular-expression literal) depends on context the lint does not track; regular-expression literals are refused")
        if t.kind == "punct" and t.text == "\\":
            add("IDENT-ESCAPE", k, "a backslash outside a string, regex or comment: a \\u escape can spell any identifier (`.\\u0064rop()` is `.drop()`), the lint cannot read it")
    closed_world(toks, lambda i_, rule_, msg_: add(rule_, i_, msg_), SAFE_METHODS | WRITE_FNS | ROLE_FNS | ADMIN_CMDS | {"createUser"})
    # closed world: a method called on the database handle (or a collection of it) that the lint does not know is a finding
    KNOWN_OPS = SAFE_METHODS | WRITE_FNS | ROLE_FNS | ADMIN_CMDS | {"createUser"}
    for k, t in enumerate(toks):
        if t.kind == "ident" and t.text in aliases and (k == 0 or toks[k - 1].text != "."):
            j = k + 1; last_call = None
            while j + 1 < len(toks) and toks[j].text == "." and toks[j + 1].kind == "ident":
                nm = toks[j + 1].text
                if j + 2 < len(toks) and toks[j + 2].text == "(":
                    last_call = nm
                    if nm not in KNOWN_OPS:
                        add("UNRECOGNISED-OPERATION", j + 1, "%s() is not an operation this lint knows: it cannot be judged, so it is refused until acknowledged" % nm)
                    cl = match_paren(toks, j + 2)
                    if cl < 0: break
                    j = cl + 1
                else:
                    last_call = None
                    j += 2

    for i, t in enumerate(toks):
        if t.kind not in ("ident", "str"):
            continue
        name = t.text
        # `name(` calls
        is_call = t.kind == "ident" and i + 1 < len(toks) and toks[i + 1].kind == "punct" and toks[i + 1].text == "("
        if name in ("$out", "$merge") and i + 1 < len(toks) and toks[i + 1].text == ":":
            add("AGG-WRITE-STAGE", i, "%s writes into a collection (%s)" % (name, "it REPLACES the target" if name == "$out" else "it merges into the target"))
        if name in SERVER_JS_KEYS and i + 1 < len(toks) and toks[i + 1].text == ":":
            add("SERVER-JS", i, "%s runs JavaScript on the server" % name)
        if not is_call:
            # command-style keys: { renameCollection: ..}, { drop: "c" }, { createUser: ..}, {setParameter: 1}
            if i + 1 < len(toks) and toks[i + 1].text == ":" and i > 0 and toks[i - 1].text in "{,":
                if name == "renameCollection": add("RENAME-COLLECTION", i, "renameCollection command")
                elif name == "drop" and i >= 2: add("DROP-COLLECTION", i, "drop command destroys the collection")
                elif name == "dropDatabase": add("DROP-DATABASE", i, "dropDatabase command")
                elif name in ROLE_FNS: add("ROLE-USER-CHANGE", i, "%s command" % name)
                elif name in ADMIN_CMDS: add("SERVER-ADMIN", i, "%s changes the server, not the schema" % name)
            continue
        close = match_paren(toks, i + 1)
        if close < 0:
            continue
        args = toks[i + 2:close]
        parts = split_args(args)
        allkeys = keys_of(args)
        keyset = {k for k, _, _ in allkeys}
        if name in ("createIndex", "createIndexes") or "createIndexes" in keyset:
            if "background" in keyset:
                add("BACKGROUND-OPTION", i, "`background` is accepted and stored in the spec but changes nothing (documented: one index-build path since 4.2)")
        if name == "dropIndex":
            first = parts[0] if parts else []
            nm = first[0].text if len(first) == 1 and first[0].kind == "str" else None
            kd = key_doc(first)
            if nm == "*":
                add("DROP-ALL-INDEXES", i, "dropIndex(\"*\") drops every secondary index")
            else:
                for d in declared:
                    if (nm is not None and nm == d["name"]) or (kd is not None and kd == d["key"]):
                        add("DROP-INDEX-DECLARED", i, "index %s is still declared and the explain gate's queries need it" % d["name"]); break
        if name == "dropIndexes":
            first = parts[0] if parts else []
            if not first or (len(first) == 1 and first[0].kind == "str" and first[0].text == "*"):
                add("DROP-ALL-INDEXES", i, "dropIndexes() drops every secondary index")
            else:
                nm = first[0].text if len(first) == 1 and first[0].kind == "str" else None
                kd = key_doc(first)
                for d in declared:
                    if (nm is not None and nm == d["name"]) or (kd is not None and kd == d["key"]):
                        add("DROP-INDEX-DECLARED", i, "index %s is still declared and the explain gate's queries need it" % d["name"]); break
        if name in ("runCommand", "adminCommand") or "collMod" in keyset:
            top = {k for k, dpt, _ in allkeys if dpt <= 1}
            if name in ("runCommand", "adminCommand"):
                first_ = parts[0] if parts else []
                string_form = len(first_) == 1 and first_[0].kind == "str"
                if string_form:
                    cmd = first_[0].text   # db.items.runCommand("drop") runs { drop: "items" }: the string is the command name
                else:
                    cmd = next((k for k, dpt, _ in allkeys if dpt <= 1), None)
                    if not first_ or first_[0].text != "{" or cmd is None:
                        add("DYNAMIC-COMMAND", i, "a command that is not a literal string or an object literal with a literal first key: the lint cannot tell which command runs")
                known = COMMAND_SAFE | COMMAND_HANDLED | ADMIN_CMDS | ROLE_FNS | {"renameCollection"}
                if cmd is not None and cmd not in known:
                    add("UNRECOGNISED-OPERATION", i, "the command %s is not one this lint knows: it cannot be judged, so it is refused until acknowledged" % cmd)
                if cmd == "dropIndexes":
                    ik = [x for x in allkeys if x[0] == "index" and x[1] <= 1]
                    iv = value_after(args, ik[0][2]) if ik else []
                    nm = iv[0].text if len(iv) == 1 and iv[0].kind == "str" else None
                    if nm == "*" or not ik:
                        add("DROP-ALL-INDEXES", i, "dropIndexes command with index \"*\" (or none) drops every secondary index")
                    else:
                        kd = key_doc(iv)
                        for d in declared:
                            if (nm is not None and nm == d["name"]) or (kd is not None and kd == d["key"]):
                                add("DROP-INDEX-DECLARED", i, "index %s is still declared and the explain gate's queries need it" % d["name"]); break
                if string_form and cmd in ADMIN_CMDS: add("SERVER-ADMIN", i, "%s changes the server, not the schema" % cmd)
                if string_form and cmd in ROLE_FNS: add("ROLE-USER-CHANGE", i, "%s: accounts belong to the bootstrap, not a migration" % cmd)
                if string_form and cmd == "dropDatabase": add("DROP-DATABASE", i, "dropDatabase destroys the database")
                if string_form and cmd == "renameCollection": add("RENAME-COLLECTION", i, "renameCollection removes the old name for every running client")
                if cmd == "convertToCapped": add("CONVERT-TO-CAPPED", i, "convertToCapped deletes every document past the cap")
                if cmd == "reIndex": add("REINDEX", i, "reIndex rebuilds every index of the collection")
                if cmd == "drop": add("DROP-COLLECTION", i, "drop command destroys the collection")
                if cmd in ("insert", "update", "delete", "findAndModify") and "writeConcern" not in top:
                    add("WRITE-WITHOUT-CONCERN", i, "%s command without a writeConcern: the deployment default decides, and it depends on the topology" % cmd)
            if "collMod" in top:
                vk = [x for x in allkeys if x[0] == "validator"]
                if vk:
                    act = [x for x in allkeys if x[0] == "validationAction"]
                    lvl = [x for x in allkeys if x[0] == "validationLevel"]
                    def lit(lst):
                        if not lst: return "absent"
                        v = value_after(args, lst[0][2])
                        return v[0].text if len(v) == 1 and v[0].kind == "str" else "dynamic"
                    a, l = lit(act), lit(lvl)
                    if a != "dynamic" and l != "dynamic" and a != "warn" and l != "moderate":
                        add("COLLMOD-VALIDATOR-NO-STAGING", i, "collMod validator with validationAction %s / validationLevel %s: enforced at once, without a warn or moderate stage first" % (a, l))
        if name == "convertToCapped":
            add("CONVERT-TO-CAPPED", i, "convertToCapped deletes every document past the cap")
        if name == "reIndex":
            add("REINDEX", i, "reIndex rebuilds every index of the collection (it blocks the collection)")
        if name in ("createIndex", "createIndexes") or "createIndexes" in keyset:
            for k_, d_, ix_ in allkeys:
                if k_ == "unique":
                    v_ = value_after(args, ix_)
                    if len(v_) == 1 and v_[0].text == "true":
                        add("UNIQUE-INDEX-ON-EXISTING", i, "a unique index built over existing data fails on the first duplicate after a full scan (an empty or new collection is the safe case: acknowledge it)")
        if name == "renameCollection":
            add("RENAME-COLLECTION", i, "renameCollection removes the old name for every running client")
        if name == "dropDatabase":
            add("DROP-DATABASE", i, "dropDatabase destroys the database")
        if name == "drop" and not parts and i > 0 and toks[i - 1].text == ".":
            add("DROP-COLLECTION", i, "drop() destroys the collection")
        if name in ROLE_FNS:
            add("ROLE-USER-CHANGE", i, "%s: accounts belong to the bootstrap, not a migration" % name)
        if name in SERVER_JS_FNS:
            add("SERVER-JS", i, "%s executes JavaScript from a string or on the server" % name)
        if name in ("updateMany", "deleteMany", "remove", "update"):
            first = parts[0] if parts else []
            empty = is_empty_filter(first)
            multi = name != "update" or any(k == "multi" and v for k, _, v in [(k, d, any(x.text == "true" for x in value_after(args, ix))) for k, d, ix in allkeys])
            if empty and multi:
                add("UPDATE-MANY-UNBOUNDED", i, "%s with an empty filter touches every document in one operation" % name)
        if name == "bulkWrite" and i > 0 and toks[i - 1].text == ".":
            ops = parts[0] if parts else []
            if not (ops and ops[0].text == "[" and ops[-1].text == "]"):
                add("BULKWRITE-UNRESOLVED", i, "the operations of bulkWrite are not an array literal: the lint cannot see what they delete or update")
            else:
                for el in split_args(ops[1:-1]):
                    ek = [x for x in keys_of(el) if x[1] <= 1]
                    if not (el and el[0].text == "{" and ek):
                        add("BULKWRITE-UNRESOLVED", i, "a bulkWrite operation that is not an object literal with a literal operation name"); continue
                    op = ek[0][0]
                    if op not in ("insertOne", "insertMany", "updateOne", "updateMany", "deleteOne", "deleteMany", "replaceOne"):
                        add("UNRECOGNISED-OPERATION", i, "the bulkWrite operation %s is not one this lint knows" % op); continue
                    if op in ("updateOne", "updateMany", "deleteOne", "deleteMany", "replaceOne"):
                        body_ = value_after(el, ek[0][2])
                        fk = [x for x in keys_of(body_) if x[0] == "filter" and x[1] <= 1]
                        if not fk or is_empty_filter(value_after(body_, fk[0][2])):
                            add("UPDATE-MANY-UNBOUNDED", i, "bulkWrite %s with an empty or absent filter touches %s" % (op, "every document" if op.endswith("Many") else "an arbitrary document"))
        if name in WRITE_FNS and i > 0 and toks[i - 1].text == ".":
            wc = [x for x in allkeys if x[0] == "writeConcern"]
            if not wc:
                add("WRITE-WITHOUT-CONCERN", i, "%s without a writeConcern: the deployment default decides, and it depends on the topology" % name)
            else:
                wv = value_after(args, wc[0][2])
                wk = keys_of(wv)
                wi = [x for x in wk if x[0] == "w"]
                if wi:
                    v = value_after(wv, wi[0][2])
                    if len(v) == 1 and v[0].text.strip("\"'") in ("0", "1"):
                        add("WRITE-CONCERN-WEAK", i, "writeConcern w:%s: acknowledged by the primary alone, a failover can roll it back" % v[0].text)
                    if len(v) == 1 and v[0].text == "majority" and not any(x[0] == "wtimeout" for x in wk):
                        add("WRITE-CONCERN-NO-TIMEOUT", i, "writeConcern majority without wtimeout waits for the majority without bound when a member is down")
    # suppressions: one rule on ONE statement; counted, listed, and an unused one is a finding
    allows = []   # [rule, statement id, line, reason, used]
    for ln, text, before in comments:
        m = ALLOW.search(text)
        if not m:
            continue
        rule, reason = m.group(1), m.group(2).strip().rstrip("*/").strip()
        if rule not in RULES:
            out.append(("UNKNOWN-RULE", path, ln, "suppression names an unknown rule %r" % rule)); continue
        if rule in UNSUPPRESSIBLE:
            out.append(("BAD-SUPPRESSION", path, ln, "%s cannot be suppressed (it could execute code, hide code or reach outside the database): fix the script" % rule)); continue
        if len(reason) < MIN_REASON:
            out.append(("NO-REASON", path, ln, "a suppression needs a reason of at least %d characters; it suppresses nothing" % MIN_REASON)); continue
        ti = None
        if before:
            same = [k for k, t in enumerate(toks) if t.line == ln]
            ti = same[-1] if same else None
        else:
            nxt = [k for k, t in enumerate(toks) if t.line > ln]
            ti = nxt[0] if nxt else None
        allows.append([rule, stmt_start(ti) if ti is not None else None, ln, reason, False])
    for rule, line, sid, reason in found:
        hit = next((a for a in allows if a[0] == rule and a[1] == sid), None)
        if hit:
            hit[4] = True; SUPP.append((rule, path, hit[2], hit[3])); continue
        out.append((rule, path, line, reason))
    for a in allows:
        if not a[4]:
            out.append(("UNUSED-SUPPRESSION", path, a[2], "this suppression of %s matches no finding on its statement: remove it" % a[0]))


def main(argv):
    allow_empty, paths, declared_files = False, [], []
    it = iter(argv)
    for a in it:
        if a == "--allow-empty": allow_empty = True
        elif a == "--declared":
            f = next(it, None)
            if f is None: print("usage: --declared FILE", file=sys.stderr); return 2
            declared_files.append(f)
        elif a.startswith("-"): print("usage: mongo_migration_lint.py [--allow-empty] [--declared FILE] DIR_OR_FILE ...", file=sys.stderr); return 2
        else: paths.append(a)
    if not paths:
        print("usage: mongo_migration_lint.py [--allow-empty] [--declared FILE] DIR_OR_FILE ...", file=sys.stderr); return 2
    declared = []
    for f in declared_files:
        try:
            for d in json.load(open(f)):
                declared.append({"name": d["name"], "key": tuple((k, ("%d" % v) if isinstance(v, int) else str(v)) for k, v in d["key"].items())})
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as e:
            print("mongo-migration-lint: --declared %s: %s" % (f, e), file=sys.stderr); return 2
    files = []
    for p in paths:
        if os.path.isdir(p):
            for r, ds, fs in os.walk(p):
                ds.sort()
                files += [os.path.join(r, f) for f in sorted(fs) if f.endswith(".js")]
        elif os.path.isfile(p):
            files.append(p)
        else:
            print("mongo-migration-lint: %s: no such file or directory" % p, file=sys.stderr); return 2
    out = []
    for f in files:
        try:
            raw = open(f, encoding="utf-8", errors="replace").read()
        except OSError as e:
            print("mongo-migration-lint: %s: %s" % (f, e), file=sys.stderr); return 2
        lint_file(f, raw, declared, out)
    warns = [x for x in out if x[0] in WARNINGS]
    out = [x for x in out if x[0] not in WARNINGS]
    for rule, f, ln, why in sorted(out, key=lambda x: (x[1], x[2], x[0])):
        print("FAIL %s %s:%d: %s" % (rule, f, ln, why))
    for rule, f, ln, why in sorted(warns, key=lambda x: (x[1], x[2])):
        print("WARN %s %s:%d: %s" % (rule, f, ln, why))
    for rule, f, ln, why in sorted(SUPP, key=lambda x: (x[1], x[2])):
        print("SUPPRESSED %s %s:%d: %s" % (rule, f, ln, why))
    if not files:
        if allow_empty:
            print("mongo-migration-lint: no .js files scanned (--allow-empty)"); return 0
        print("FAIL NOTHING-SCANNED %s: no .js file under it" % " ".join(paths)); return 1
    print("mongo-migration-lint: %d file(s), %d finding(s), %d warning(s), %d suppression(s)" % (len(files), len(out), len(warns), len(SUPP)))
    return 1 if out else 0


sys.exit(main(sys.argv[1:]))
