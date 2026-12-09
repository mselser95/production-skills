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
#   SHADOWS-GLOBAL / NESTED-DECLARATION / REDECLARED-NAME   a declared name equal to ANY shell or runner global (enumerated from the pinned mongosh, see MONGOSH_GLOBALS); a declaration that is not
#                            top-level / an arrow parameter / `for (const x of EXPR)`; a name declared twice. A name is usable only where its declaration is in force (ROOT-IDENTIFIER otherwise)
#   UNRESOLVED-BINDING / REASSIGNED-BINDING   x.y of a binding whose initialiser the lint did not classify as plain data; a name assigned again, or an assignment into a global / DECLARED / the handle
#   FILTER-UNRESOLVED        the filter of a write method, of a bulkWrite operation or of a delete/update/findAndModify/bulkWrite COMMAND is not an object literal with a bounding key
#   OBJECT-UNRESOLVED / NAME-ESCAPE   an object literal with a duplicate key, a computed key, a spread, a method/getter/setter or `__proto__`; a name (command, collection, key, member) written with an escape or non-ASCII
#   TTL-INDEX                expireAfterSeconds in createIndex/createIndexes/collMod: the server deletes documents in bulk
#   runCommand("name", options)  is { name: <collection>, ...options } on the shell: the options are judged as the object form (DYNAMIC-COMMAND when not a literal); aggregate(pipeline, { out }) is an $out
#   Every assignment operator, ++/--, delete and member write is REASSIGNED-BINDING: the one write left is the initialiser of a declaration.
# Suppressible: only SUPPRESSIBLE below (nothing that can execute code, reach outside the database or destroy or alter data in bulk); every other rule is refused unsuppressibly (BAD-SUPPRESSION).
# Suppression: `// ddl-lint: allow <rule> <reason of 10+ characters>` silences ONE rule on ONE statement: the one with code on the comment's own line (the last statement ending there), or the next statement after an own-line
# comment. Every suppression that silenced something is printed (`SUPPRESSED ...`) and counted in the last line; one that silences nothing is a finding (UNUSED-SUPPRESSION). The reason is mandatory:
# one without it is itself a finding (NO-REASON) and suppresses nothing; an unknown rule name is a finding (UNKNOWN-RULE).
#
# WHAT IT CANNOT SEE: a variable (`{ collMod: c, validator: v }` has no literal validator, so no finding: the module's own gate checks the declarative schema files; a SPREAD is refused);
# `load()`ed files, a collection that is empty or small, the real topology (an arbiter changes the default write concern); a literal filter whose predicate matches everything.
# Exit: 0 clean / 1 findings or nothing scanned / 2 usage, unreadable file, python3 missing.
import json, os, re, sys

RULES = ("BACKGROUND-OPTION", "DROP-INDEX-DECLARED", "DROP-ALL-INDEXES", "COLLMOD-VALIDATOR-NO-STAGING", "UPDATE-MANY-UNBOUNDED", "RENAME-COLLECTION",
         "DROP-DATABASE", "DROP-COLLECTION", "ROLE-USER-CHANGE", "WRITE-WITHOUT-CONCERN", "WRITE-CONCERN-WEAK", "SERVER-ADMIN", "SERVER-JS",
         "CONVERT-TO-CAPPED", "AGG-WRITE-STAGE", "REINDEX", "UNIQUE-INDEX-ON-EXISTING", "WRITE-CONCERN-NO-TIMEOUT", "UNRECOGNISED-OPERATION", "IDENT-ESCAPE", "AMBIGUOUS-SYNTAX", "FORBIDDEN-IDENTIFIER", "HANDLE-AS-VALUE", "COMPUTED-MEMBER", "OPTIONAL-CHAIN", "CALL-APPLY-BIND",
         "TEMPLATE-SUBSTITUTION", "ROOT-IDENTIFIER", "DYNAMIC-COMMAND", "BULKWRITE-UNRESOLVED", "SHADOWS-GLOBAL", "NESTED-DECLARATION", "REDECLARED-NAME",
         "UNRESOLVED-BINDING", "REASSIGNED-BINDING", "FILTER-UNRESOLVED", "OBJECT-UNRESOLVED", "NAME-ESCAPE", "TTL-INDEX", "OPTIONS-UNRESOLVED", "VIEW-CREATE", "WRITE-IN-LOOP", "BYPASS-VALIDATION", "VALIDATION-RELAXED", "VALIDATION-OFF")
MIN_REASON = 10
SUPP = []   # (rule, path, line, reason) of every suppression that silenced a finding
WARNINGS = ("BACKGROUND-OPTION",)   # printed as WARN, never failing
SAFE_METHODS = {"find", "findOne", "countDocuments", "estimatedDocumentCount", "count", "distinct", "aggregate", "getIndexes", "getCollectionInfos", "getCollectionNames",
                "getSiblingDB", "getCollection", "getDB", "createCollection", "stats", "isCapped", "explain", "hello", "version", "getName", "hideIndex", "unhideIndex",
                "toArray", "forEach", "itcount", "hasNext", "next", "sort", "limit", "skip", "length", "map", "filter", "print", "printjson", "sleep", "getMongo",
                "auth", "runCommand", "adminCommand", "createIndex", "createIndexes", "dropIndex", "dropIndexes", "drop", "dropDatabase", "renameCollection", "convertToCapped", "reIndex"}
COMMAND_SAFE = {"find", "aggregate", "count", "distinct", "ping", "hello", "isMaster", "buildInfo", "listIndexes", "listCollections", "listDatabases", "collStats", "dbStats",
                "serverStatus", "getParameter", "create", "hostInfo", "connectionStatus", "explain"}
COMMAND_HANDLED = {"createIndexes", "collMod", "drop", "dropDatabase", "dropIndexes", "renameCollection", "convertToCapped", "reIndex", "insert", "update", "delete", "findAndModify", "findandmodify", "bulkWrite"}
ALLOW = re.compile(r"ddl-lint:\s*allow\b\s*(\S*)\s*(.*)$", re.I)
ROLE_FNS = {"createUser", "updateUser", "dropUser", "dropAllUsersFromDatabase", "grantRolesToUser", "revokeRolesFromUser", "changeUserPassword", "createRole",
            "updateRole", "dropRole", "dropAllRolesFromDatabase", "grantPrivilegesToRole", "revokePrivilegesFromRole", "grantRolesToRole", "revokeRolesFromRole"}
WRITE_FNS = {"insertOne", "insertMany", "updateOne", "updateMany", "replaceOne", "deleteOne", "deleteMany", "bulkWrite", "findOneAndUpdate", "findOneAndReplace",
             "findOneAndDelete", "findAndModify", "remove", "update", "save", "insert"}
ADMIN_CMDS = {"applyOps", "setParameter", "shutdown", "replSetReconfig", "replSetStepDown", "setFeatureCompatibilityVersion", "fsync", "killOp", "killAllSessions", "setClusterParameter",
              "setDefaultRWConcern", "replSetInitiate", "replSetFreeze", "compact"}
SERVER_JS_FNS = {"eval", "Function", "mapReduce", "load"}
SERVER_JS_KEYS = {"$where", "$function", "$accumulator"}
REGEX_OR_CONTEXTUAL = {"return", "typeof", "instanceof", "in", "of", "new", "delete", "void", "throw", "case", "do", "else", "yield", "await", "async", "let", "static", "get", "set"}
PUNCT_BEFORE_REGEX = set("(,=:[!&|?{};+-*%<>~^") | {"return", "typeof", "case", "in", "of", "void", "delete", "throw", "else", "do"}


class Tok:
    __slots__ = ("kind", "text", "line", "ctrl", "esc", "ws")

    def __init__(self, kind, text, line, ctrl=False, esc=False, ws=False):
        self.kind, self.text, self.line, self.ctrl, self.esc, self.ws = kind, text, line, ctrl, esc, ws   # ws: whitespace (or nothing) right before a punctuation token: `+ +` is two operators, `++` is one   # esc: a string that held a backslash escape or a non-ASCII character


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
            j = i + 1; buf = []; esc_ = False
            while j < n and raw[j] != c and raw[j] != "\n":
                if raw[j] == "\\" and j + 1 < n:
                    buf.append(raw[j + 1]); j += 2; esc_ = True; continue
                if ord(raw[j]) > 127: esc_ = True
                buf.append(raw[j]); j += 1
            toks.append(Tok("str", "".join(buf), line, esc=esc_)); code_on_line = True; i = j + 1; continue
        if c == "`":
            if i > i0 and re.match(r"[\w$)\]]", raw[i - 1]):
                toks.append(Tok("tmpl", "tagged", line))   # a tagged template runs a function on the text: refused by the closed-world pass
            j = i + 1; buf = []; start_line = line; esc_ = False
            while j < n and raw[j] != "`":
                if raw[j] == "\\" and j + 1 < n:
                    buf.append(raw[j + 1]); j += 2; esc_ = True; continue
                if ord(raw[j]) > 127: esc_ = True
                if raw.startswith("${", j):
                    toks.append(Tok("tmpl", "${", line))   # a substitution is code the lint reads (below) AND something the closed-world pass refuses
                    sub, j2 = tokenize(raw, comments, line, j + 2, True)
                    toks.append(Tok("punct", "(", line)); toks.extend(sub); toks.append(Tok("punct", ")", line))
                    line += raw.count("\n", j, j2); j = j2; continue
                if raw[j] == "\n": line += 1
                buf.append(raw[j]); j += 1
            toks.append(Tok("str", "".join(buf), start_line, esc=esc_)); code_on_line = True; i = j + 1; continue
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
            toks.append(Tok("punct", c, line, pstack.pop() if pstack else False, ws=(i == 0 or raw[i - 1] in " \t\r\n\f\v"))); code_on_line = True; i += 1; continue
        toks.append(Tok("punct", c, line, ws=(i == 0 or raw[i - 1] in " \t\r\n\f\v"))); code_on_line = True; i += 1
    return toks, i


def normalise_brackets(toks):
    """obj["name"] with a literal identifier-like string -> obj.name (so db["items"]["drop"]() is the call drop())"""
    out, k = [], 0
    while k < len(toks):
        t = toks[k]
        if (t.kind == "punct" and t.text == "[" and k + 2 < len(toks) and toks[k + 1].kind == "str" and re.fullmatch(r"[A-Za-z_$][\w$]*", toks[k + 1].text or "") and not toks[k + 1].esc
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
# SUPPRESSIBLE is the short list, by one criterion: a rule may be acknowledged only when what it flags CANNOT execute code, reach outside the database, or destroy or alter data in
# bulk (documents, collections, accounts, the server). Everything else is UNSUPPRESSIBLE: a suppression that names it is itself a finding (BAD-SUPPRESSION) and silences nothing.
# What is left are rules about HOW a bounded change is made (durability of a write, an index that a query needs, how a validator is staged, a build that may fail or block).
SUPPRESSIBLE = {"BACKGROUND-OPTION", "DROP-INDEX-DECLARED", "DROP-ALL-INDEXES", "COLLMOD-VALIDATOR-NO-STAGING", "WRITE-WITHOUT-CONCERN", "WRITE-CONCERN-WEAK", "WRITE-CONCERN-NO-TIMEOUT",
                "UNIQUE-INDEX-ON-EXISTING", "REINDEX", "VALIDATION-RELAXED"}
UNSUPPRESSIBLE = set(RULES) - SUPPRESSIBLE
# ---- scope, bindings and the names a script may not take (a declared name must never equal anything that already resolves in the shell or the runner) ----
# MONGOSH_GLOBALS: ENUMERATED, not guessed, from the module's pinned image mongo:8.0.34@sha256:b9924c330a8bbc5800fe9c69f04a84e221eca7b28fd049a0354147d9908fa142 with
#   mongosh --nodb --quiet --eval 'print(JSON.stringify(Object.getOwnPropertyNames(globalThis).sort()))'
# (no server needed): 261 own names of the global object, 247 of them identifier-shaped (the rest are `@@@mdb.signatures@@@` and module paths such as `stream/web`), plus the CommonJS
# names `module`, `exports`, `__dirname`, `__filename`. Re-enumerate when the image is bumped (selftest does not: it has no mongosh).
MONGOSH_GLOBALS = frozenset("""
AbortController AbortSignal AggregateError Array ArrayBuffer AsyncDisposableStack Atomics BSONRegExp BSONSymbol BigInt BigInt64Array BigUint64Array BinData Binary Blob
Boolean BroadcastChannel Buffer ByteLengthQueuingStrategy CloseEvent Code CompressionStream CountQueuingStrategy Crypto CryptoKey CustomEvent DBQuery DBRef DOMException
DataView Date Decimal128 DecompressionStream DisposableStack Double EJSON Error EvalError Event EventTarget File FinalizationRegistry Float16Array Float32Array
Float64Array FormData Function Headers HexData ISODate Infinity Int16Array Int32 Int32Array Int8Array Intl Iterator JSON LegacyCSharpUUID LegacyJavaUUID LegacyPythonUUID
Long MD5 Map Math MaxKey MessageChannel MessageEvent MessagePort MinKey Mongo MongoshAsyncWriterError NaN Navigator Number NumberDecimal NumberInt NumberLong Object
ObjectId Performance PerformanceEntry PerformanceMark PerformanceMeasure PerformanceObserver PerformanceObserverEntryList PerformanceResourceTiming Promise Proxy
RangeError ReadableByteStreamController ReadableStream ReadableStreamBYOBReader ReadableStreamBYOBRequest ReadableStreamDefaultController ReadableStreamDefaultReader
ReferenceError Reflect RegExp Request Response Set SharedArrayBuffer String SubtleCrypto SuppressedError Symbol SyntaxError TextDecoder TextDecoderStream TextEncoder
TextEncoderStream Timestamp TransformStream TransformStreamDefaultController TypeError TypedArray URIError URL URLPattern URLSearchParams UUID Uint16Array Uint32Array
Uint8Array Uint8ClampedArray WeakMap WeakRef WeakSet WebAssembly WebSocket WritableStream WritableStreamDefaultController WritableStreamDefaultWriter __dirname __filename
__zod_globalConfig __zod_globalRegistry _arrayLikeToArray _arrayWithHoles _iterableToArrayLimit _nonIterableRest _print _slicedToArray _unsupportedIterableToArray
_untrackedShow allowedDriverRequire assert async_hooks atob bsonsize btoa buffer buildInfo child_process clearImmediate clearInterval clearTimeout cls cluster config
connect console constants convertShardKeyToHashed crypto db decodeURI decodeURIComponent dgram diagnostics_channel disableTelemetry dns domain edit enableTelemetry
encodeURI encodeURIComponent escape eval events exit exports fetch fs global globalThis help history http http2 https inspector isFinite isInteractive isNaN it load log
module navigator net origArraySort origFptS origTypedArraySort os parseFloat parseInt passwordPrompt path perf_hooks performance print printjson process punycode
querystring queueMicrotask quit readline repl require rs setImmediate setInterval setTimeout sh show sleep snippet sp stream string_decoder structuredClone sys timers tls
trace_events tty undefined unescape url use util v8 version vm wasi worker_threads zlib
""".split())
# the runner (bootstrap/migrate.js) is an IIFE: none of its bindings is visible to a migration. These names are the ones it USED to leak (and the one it injects, DECLARED);
# a migration that declares one is refused all the same, so a runner that stops hiding them cannot be exploited by a name a script already took
RUNNER_GLOBALS = frozenset({"DECLARED", "schemas", "indexes", "readDir", "dir", "done", "files", "migrations"})
# deny-by-default extras: old shell helpers and file helpers that a pinned image of another version may carry
EXTRA_DENY = frozenset({"cat", "cd", "pwd", "ls", "hostname", "tojson", "tojsononeline", "printjsononeline", "tojsonObject", "getMemInfo", "isInteractive", "passwordPrompt",
                        "benchmark", "run", "runProgram", "runMongoProgram", "removeFile", "listFiles", "mkdir", "pathExists", "_isWindows", "cursor", "connect", "db", "ObjectID"})
READ_METHODS = {"find", "findOne", "countDocuments", "estimatedDocumentCount", "count", "distinct", "aggregate", "getIndexes", "getCollectionInfos", "getCollectionNames",
                "toArray", "itcount", "sort", "limit", "skip", "hasNext", "next", "map", "filter", "explain"}   # a chain of these from a handle yields plain data
DATA_KEYWORDS = {"true", "false", "null", "undefined", "NaN", "Infinity", "new", "typeof", "void"}
FILTER_METHODS = {"updateOne", "updateMany", "replaceOne", "deleteOne", "deleteMany", "findOneAndUpdate", "findOneAndReplace", "findOneAndDelete", "remove", "update"}
NAME_CALLS = {"getSiblingDB", "getCollection", "getDB", "createCollection", "runCommand", "adminCommand", "dropIndex", "dropIndexes", "renameCollection", "drop", "hideIndex", "unhideIndex",
              "dropDatabase", "getCollectionInfos"}   # a string given to one of these NAMES a database, a collection, an index or a command: it must be plain ASCII with no escape
COMMAND_FILTERED = {"delete", "update", "findAndModify", "findandmodify", "bulkWrite"}   # commands whose filters are judged like their method forms


def split_idx(toks, a, b):
    """index ranges (start, end exclusive) of the top-level comma-separated pieces of toks[a:b]"""
    out, d, s = [], 0, a
    for j in range(a, b):
        t = toks[j]
        if t.kind == "punct" and t.text in ("(", "[", "{"): d += 1
        elif t.kind == "punct" and t.text in (")", "]", "}"): d -= 1
        elif d == 0 and t.kind == "punct" and t.text == ",":
            out.append((s, j)); s = j + 1
    if s < b: out.append((s, b))
    return out


def obj_entries(toks, a, b):
    """the entries of the object literal body toks[a:b] -> (entries [(key text, key index, value start, value end)], problems [(index, message)]).
    A spread, a computed key, a method, a getter/setter, a `__proto__` key and a duplicate key are problems: JavaScript keeps the LAST duplicate and runs the rest, the lint reads the first."""
    entries, problems, seen = [], [], set()
    for s, e in split_idx(toks, a, b):
        t0 = toks[s]
        if t0.kind == "punct" and t0.text == "." and s + 2 < e and toks[s + 1].text == "." and toks[s + 2].text == ".":
            problems.append((s, "a spread (...x): the keys it adds are not written down")); continue
        if t0.kind == "punct" and t0.text == "[":
            problems.append((s, "a computed key ([expr]: ...): the key is not written down")); continue
        if t0.kind not in ("ident", "str", "num"):
            problems.append((s, "an entry that is not `key: value`")); continue
        if e - s >= 2 and toks[s + 1].kind == "punct" and toks[s + 1].text == ":":
            vs = s + 2
        elif e - s == 1 and t0.kind == "ident":
            vs = e   # shorthand `{ name }`: the key is written down, the value is an identifier the root rules judge
        else:
            problems.append((s, "a method, getter, setter or default (`name() {}`, `get x() {}`) in an object: code that runs when the object is read or written")); continue
        key = t0.text
        if key == "__proto__": problems.append((s, "a `__proto__` key: it changes the prototype instead of adding a key"))
        if key in seen: problems.append((s, "the key %r appears twice: JavaScript keeps the LAST one, and the lint cannot tell which one decides" % key))
        seen.add(key)
        entries.append((key, s, vs, e))
    return entries, problems


def is_object_start(toks, k):
    """True when the `{` at toks[k] opens an object LITERAL (an expression), not a block or a class/function body"""
    if toks[k].kind != "punct" or toks[k].text != "{" or k == 0: return False
    p = toks[k - 1]
    if p.kind == "punct": return p.text in ("(", ",", ":", "[", "?", "!", "&", "|", "+", "-", "*", "%", "=")
    return p.kind == "ident" and p.text in ("return", "typeof", "case", "void", "throw", "delete", "new", "yield", "await", "in", "of", "instanceof")


def arrow_body_end(toks, b):
    """index of the last token of an arrow function's body that starts at toks[b]"""
    n = len(toks)
    if b >= n: return n - 1
    if toks[b].kind == "punct" and toks[b].text == "{":
        cl = match_paren(toks, b)
        return cl if cl > 0 else n - 1
    d, j = 0, b
    while j < n:
        t = toks[j]
        if t.kind == "punct":
            if t.text in ("(", "[", "{"): d += 1
            elif t.text in (")", "]", "}"):
                if d == 0: return j - 1
                d -= 1
            elif d == 0 and t.text in (",", ";"): return j - 1
        j += 1
    return n - 1


def binding_pattern(toks, k):
    """the names bound by the pattern that starts at toks[k] (an identifier, `{...}` or `[...]`; defaults skipped) -> ([(name, index)], index after it)"""
    n = len(toks)
    if k >= n: return [], k
    t = toks[k]
    if t.kind == "ident" and t.text not in JS_KEYWORDS: return [(t.text, k)], k + 1
    if t.kind == "punct" and t.text in ("{", "["):
        cl = match_paren(toks, k)
        if cl < 0: return [], k + 1
        out, d, m, skip = [], 0, k + 1, False
        while m < cl:
            u = toks[m]
            if u.kind == "punct" and u.text in ("(", "[", "{"): d += 1
            elif u.kind == "punct" and u.text in (")", "]", "}"): d -= 1
            if u.kind == "punct" and u.text == "," and d == 0: skip = False
            elif u.kind == "punct" and u.text == "=" and d == 0: skip = True
            elif u.kind == "ident" and not skip and not (m + 1 < n and toks[m + 1].text == ":") and u.text not in JS_KEYWORDS and not (m > 0 and toks[m - 1].text == "."):
                out.append((u.text, m))
            m += 1
        return out, cl + 1
    return [], k + 1


class Scope:
    """what a script declares, WHERE each name is visible, and what each name holds: `visible(name, k)` is true only inside a range where a declaration of the name is in force"""

    def __init__(self):
        self.rng, self.kind, self.first, self.bindk = {}, {}, {}, set()
        self.path = {}   # a name that holds a DECLARED member -> the path of that member under DECLARED ("*" for an index or a loop element)

    def visible(self, name, k):
        return any(s <= k <= e for s, e in self.rng.get(name, ()))


def is_declared_chain(seq, base, sc):
    """True when seq (first token at absolute index base) is a DIRECT member chain of DECLARED, of the loop variable of a `for (const x of DECLARED....)`, or of a `const x = DECLARED....` alias:
    ROOT(.name | [number | "string"])*, no call, no operator. Its content is checked statically by the module check (mongo-check.sh), so it may stand where a literal may."""
    if not seq or seq[0].kind != "ident": return False
    if seq[0].text != "DECLARED" and not (sc is not None and sc.kind.get(seq[0].text) == "declared" and base >= 0 and sc.visible(seq[0].text, base)): return False
    j = 1
    while j < len(seq):
        if seq[j].kind == "punct" and seq[j].text == "." and j + 1 < len(seq) and seq[j + 1].kind == "ident" and seq[j + 1].text not in FORBIDDEN_IDENTS: j += 2
        elif seq[j].kind == "punct" and seq[j].text == "[" and j + 2 < len(seq) and seq[j + 1].kind in ("num", "str") and seq[j + 2].kind == "punct" and seq[j + 2].text == "]": j += 3
        else: return False
    return True


def chain_path(seq, base, sc):
    """the path of a DECLARED member chain under DECLARED (`DECLARED.schemas.items.validator` -> [schemas, items, validator]; an index or a loop element is "*"), or None"""
    if not is_declared_chain(seq, base, sc): return None
    path = [] if seq[0].text == "DECLARED" else list(sc.path.get(seq[0].text, ["?"]))
    j = 1
    while j < len(seq):
        if seq[j].text == ".": path.append(seq[j + 1].text); j += 2
        else: path.append("*" if seq[j + 1].kind == "num" else seq[j + 1].text); j += 3
    return path


def scope_pass(toks, add, handles, bind_old):
    """The strictly safer scoping: every declaration is at the TOP LEVEL of the script, or is an arrow-function parameter, or the binding of a top-level `for (const x of EXPR)`;
    every declared name is UNIQUE in the file and equals no global of the shell or the runner; a name is usable only AFTER its declaration (arrow parameter: inside its arrow; loop
    binding: inside its loop). Anything else is refused: NESTED-DECLARATION, REDECLARED-NAME, SHADOWS-GLOBAL. Returns the Scope."""
    n = len(toks)
    sc = Scope()
    nest, d = [0] * (n + 1), 0
    for k, t in enumerate(toks):
        nest[k] = d
        if t.kind == "punct":
            if t.text in ("(", "[", "{"): d += 1
            elif t.text in (")", "]", "}"): d = max(0, d - 1)
    nest[n] = d

    def declare(name, k, s, e, kd, path=None):
        if name in RESERVED_NAMES:
            add(k, "SHADOWS-GLOBAL", "`%s` is a name the shell or the runner already resolves (a mongosh global, a runner binding, or a name on the deny list): declaring it anywhere would let the script reach that global through its own binding" % name)
        if name in sc.first:
            add(k, "REDECLARED-NAME", "`%s` is declared twice in this script (or an arrow parameter shadows it): every declared name must be unique, so the lint can tell which one a use means" % name)
            kd = "bad"
        else:
            sc.first[name] = k
        sc.rng.setdefault(name, []).append((s, e)); sc.kind[name] = kd; sc.bindk.add(k)
        if path is not None and kd == "declared": sc.path[name] = path

    def is_data(seq, base):
        """True when the initialiser seq (tokens, first one at absolute index base) is plain data the lint has itself classified: literals, DECLARED, globals of the allow list,
        arrow callbacks over data, names already classified as data, and read-only chains from the database handle"""
        if not seq: return False
        if seq[0].kind == "ident" and seq[0].text in handles:
            els, _end = chain_from(seq, 0)
            if not els or any(e[1] is not None and e[0] not in READ_METHODS for e in els): return False
        for idx, t in enumerate(seq):
            prev = seq[idx - 1] if idx else None
            nxt = seq[idx + 1] if idx + 1 < len(seq) else None
            if t.kind in ("num", "str"): continue
            if t.kind in ("tmpl", "ambig"): return False
            if t.kind == "punct":
                if t.text in ("\\", "`", "@", "#", ";"): return False
                if t.text == "=" and nxt is not None and nxt.text == ">" and nest[base + idx] == nest[base]: return False   # an arrow at the top of the initialiser: a function, not data
                continue
            spread = prev is not None and prev.text == "." and idx >= 3 and seq[idx - 2].text == "." and seq[idx - 3].text == "."
            if prev is not None and prev.text == "." and not spread: continue
            if nxt is not None and nxt.text == ":" and prev is not None and prev.text in ("{", ","): continue
            nm = t.text
            if nm in DATA_KEYWORDS or nm in FREE_ALLOW or nm in GLOBAL_ROOTS or nm in INJECTED_ROOTS: continue
            if idx == 0 and nm in handles: continue
            if sc.kind.get(nm) in ("data", "declared") and sc.visible(nm, base + idx): continue
            return False
        return True

    # arrow parameters: visible inside the arrow only
    for k in range(1, n - 1):
        if not (toks[k].kind == "punct" and toks[k].text == "=" and toks[k + 1].kind == "punct" and toks[k + 1].text == ">"): continue
        end = arrow_body_end(toks, k + 2)
        if toks[k - 1].kind == "ident" and toks[k - 1].text not in JS_KEYWORDS:
            declare(toks[k - 1].text, k - 1, k - 1, end, "data")
        elif toks[k - 1].kind == "punct" and toks[k - 1].text == ")":
            m = k - 1
            dd = 0
            while m >= 0:
                if toks[m].text == ")" and toks[m].kind == "punct": dd += 1
                elif toks[m].text == "(" and toks[m].kind == "punct":
                    dd -= 1
                    if dd == 0: break
                m -= 1
            if m < 0: continue
            for ps, pe in split_idx(toks, m + 1, k - 1):
                j = ps
                while j < pe and toks[j].kind == "punct" and toks[j].text == ".": j += 1
                for nm, ix in binding_pattern(toks, j)[0]:
                    declare(nm, ix, m, end, "data")
    # declarations
    for k, t in enumerate(toks):
        if t.kind == "ident" and t.text in ("function", "class", "catch") and not (k > 0 and toks[k - 1].text == "."):
            add(k, "NESTED-DECLARATION", "`%s`: only top-level const/let/var, `for (const x of EXPR)` and arrow-function parameters are supported; a function, class or catch binding opens a scope the lint does not follow (write an arrow function)" % t.text)
        if not (t.kind == "ident" and t.text in ("const", "let", "var")) or (k > 0 and toks[k - 1].text == "."): continue
        forhead = k >= 2 and toks[k - 1].kind == "punct" and toks[k - 1].text == "(" and toks[k - 2].kind == "ident" and toks[k - 2].text == "for" and nest[k] == 1
        if nest[k] != 0 and not forhead:
            add(k, "NESTED-DECLARATION", "`%s` inside a block, function or expression: a declaration must be at the top level of the script (the lint resolves names only there)" % t.text)
            continue
        names, j = binding_pattern(toks, k + 1)
        if not names:
            add(k, "NESTED-DECLARATION", "a declaration the lint cannot read (no binding name after `%s`)" % t.text); continue
        if forhead:
            if j < n and toks[j].kind == "ident" and toks[j].text in ("of", "in"):
                cl = match_paren(toks, k - 1)
                if cl < 0: add(k, "NESTED-DECLARATION", "an unclosed for head"); continue
                kd = "declared" if is_declared_chain(toks[j + 1:cl], j + 1, sc) else ("data" if is_data(toks[j + 1:cl], j + 1) else "bad")
                bend = arrow_body_end(toks, cl + 1)
                cp = chain_path(toks[j + 1:cl], j + 1, sc)
                for nm, ix in names: declare(nm, ix, cl + 1, bend, kd, path=(cp + ["*"] if cp is not None and len(names) == 1 else ["?"]))
            else:
                add(k, "NESTED-DECLARATION", "a `for` head that declares: only `for (const x of EXPR)` is supported")
            continue
        init, m = None, j
        if j < n and toks[j].kind == "punct" and toks[j].text == "=" and not (j + 1 < n and toks[j + 1].text in ("=", ">")):
            m, dd, multi = j + 1, 0, False
            while m < n:
                u = toks[m]
                if u.kind == "punct":
                    if u.text in ("(", "[", "{"): dd += 1
                    elif u.text in (")", "]", "}"): dd -= 1
                    elif dd == 0 and u.text == ";": break
                    elif dd == 0 and u.text == ",": multi = True
                m += 1
            init = toks[j + 1:m]
            if multi: add(k, "NESTED-DECLARATION", "several declarators in one statement (`const a = 1, b = 2`): one declarator per statement")
        elif j < n and toks[j].kind == "punct" and toks[j].text == ",":
            add(k, "NESTED-DECLARATION", "several declarators in one statement (`const a, b`): one declarator per statement")
        if init is None: kd = "data"
        elif len(names) == 1 and names[0][0] in handles and toks[k + 1].kind == "ident": kd = "handle"
        elif is_declared_chain(init, j + 1, sc): kd = "declared"
        elif is_data(init, j + 1): kd = "data"
        else: kd = "bad"
        cp = chain_path(init, j + 1, sc) if kd == "declared" else None
        for nm, ix in names: declare(nm, ix, m + 1, n, kd, path=(cp if cp is not None and len(names) == 1 else ["?"]))
    # names the older collector saw (function names, parameters, catch bindings, class names) that are shell or runner globals are refused wherever they sit
    for ix in sorted(bind_old):
        if ix not in sc.bindk and toks[ix].text in RESERVED_NAMES:
            add(ix, "SHADOWS-GLOBAL", "`%s` is a name the shell or the runner already resolves: declaring it anywhere is refused" % toks[ix].text)
    return sc


ARRAY_MUTATORS = {"push", "pop", "shift", "unshift", "splice", "sort", "reverse", "fill", "copyWithin"}
OP_CHARS = ("+", "-", "*", "/", "%", "&", "|", "^", "<", ">", "?")


def assignments(toks, add, sc, handles):
    """REASSIGNED-BINDING, fail-closed. EVERY assignment operator (=  +=  -=  *=  /=  %=  **=  <<=  >>=  >>>=  &=  |=  ^=  &&=  ||=  ??=), `++` / `--` and `delete` is a write, and the ONLY write
    allowed is the initialiser of a declaration (`const x = ...`, a default in a pattern or an arrow parameter). Anything else is refused: a name keeps the one value classified at its
    declaration, nothing is written into a global, DECLARED, the handle or a member of any binding (DECLARED is frozen at run time and refused here), an unresolved target is refused."""
    n = len(toks)
    for k, t in enumerate(toks):
        if t.kind == "ident" and t.text == "delete" and not (k > 0 and toks[k - 1].text == ".") and not (k + 1 < n and toks[k + 1].text == ":"):
            add(k, "REASSIGNED-BINDING", "`delete` removes a property: a write the lint does not allow (DECLARED is frozen at run time, and refused here)")
        if t.kind == "ident" and t.text == "for" and k + 1 < n and toks[k + 1].text == "(" and not (k > 0 and toks[k - 1].text == "."):
            cl = match_paren(toks, k + 1)
            first = toks[k + 2].text if k + 2 < n else ""
            if cl > 0 and first not in ("const", "let", "var"):
                dd = 0
                for m in range(k + 1, cl):
                    u = toks[m]
                    if u.kind == "punct" and u.text in ("(", "[", "{"): dd += 1
                    elif u.kind == "punct" and u.text in (")", "]", "}"): dd -= 1
                    elif dd == 1 and u.kind == "ident" and u.text in ("of", "in"):
                        add(k, "REASSIGNED-BINDING", "a `for (x %s ...)` head without a declaration assigns to an existing binding, a member or an implicit global on every turn: only `for (const x of EXPR)` is supported" % u.text); break
        if t.kind == "ident" and t.text in ARRAY_MUTATORS and k > 0 and toks[k - 1].text == "." and k + 1 < n and toks[k + 1].text == "(":
            m, root = k - 1, None
            while m >= 1 and toks[m].text == ".":
                j2 = m - 1
                while j2 >= 0 and toks[j2].text == "]":   # skip an index `[0]` on the way to the root
                    dd = 0
                    while j2 >= 0:
                        if toks[j2].text == "]": dd += 1
                        elif toks[j2].text == "[":
                            dd -= 1
                            if dd == 0: break
                        j2 -= 1
                    j2 -= 1
                if j2 >= 0 and toks[j2].kind == "ident":
                    root = toks[j2]
                    if j2 >= 1 and toks[j2 - 1].text == ".": m = j2 - 1; continue
                break
            if root is not None and root.kind == "ident" and (root.text == "DECLARED" or sc.kind.get(root.text) == "declared"):
                add(k, "REASSIGNED-BINDING", "`.%s()` mutates the declarative data it is called on (DECLARED is frozen at run time, and refused here)" % t.text)
        if t.kind == "punct" and t.text in ("+", "-") and k + 1 < n and toks[k + 1].kind == "punct" and toks[k + 1].text == t.text and not toks[k + 1].ws:
            add(k, "REASSIGNED-BINDING", "`%s%s` writes to its operand: increments and decrements are refused" % (t.text, t.text))
        if not (t.kind == "punct" and t.text == "=") or k == 0: continue
        nx = toks[k + 1] if k + 1 < n else None
        pv = toks[k - 1]
        if nx is not None and nx.kind == "punct" and nx.text in ("=", ">"): continue   # == === =>
        if pv.kind == "punct" and pv.text in ("=", "!"): continue                       # == != (the second `=` of ===)
        run, j = "", k - 1
        while j >= 0 and toks[j].kind == "punct" and toks[j].text in OP_CHARS and len(run) < 3:
            run = toks[j].text + run; j -= 1
        if run in ("<", ">"): continue                                                  # <= >=
        if pv.kind == "punct" and pv.text in ("}", "]"):   # `const { a } = x` / `const [a] = x`: a declaration, not an assignment
            dd, m = 0, k - 1
            while m >= 0:
                if toks[m].kind == "punct" and toks[m].text in ("}", "]"): dd += 1
                elif toks[m].kind == "punct" and toks[m].text in ("{", "["):
                    dd -= 1
                    if dd == 0: break
                m -= 1
            if m > 0 and toks[m - 1].kind == "ident" and toks[m - 1].text in ("const", "let", "var"): continue
        if run == "" and toks[j].kind == "ident" and j in sc.bindk and not (j > 0 and toks[j - 1].text == "."): continue   # the initialiser of a declaration
        target = toks[j].text if j >= 0 else "?"
        add(k, "REASSIGNED-BINDING", "an assignment (`%s=`) to `%s` or to something the lint cannot resolve: a declared name is never assigned again, and nothing is written into a global, DECLARED, the handle or a member" % (run, target))
RESERVED_NAMES = MONGOSH_GLOBALS | RUNNER_GLOBALS | EXTRA_DENY | FORBIDDEN_IDENTS | FREE_ALLOW | GLOBAL_ROOTS | INJECTED_ROOTS | JS_KEYWORDS | {"db", "DECLARED"}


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


def closed_world(toks, add, known_ops, sc):
    """add(token index, rule id, message); sc is the Scope (where each declared name is visible, what it holds)"""
    n = len(toks)
    roots, decl = {"db"}, set()
    names, bind = declared_names(toks)
    bind = bind | sc.bindk
    for k in range(n - 3):   # `const NAME = db.getSiblingDB("lit")` / `... .getCollection("lit")`: NAME is another root, bound by the same rules
        if toks[k].kind == "ident" and toks[k].text == "const" and toks[k + 1].kind == "ident" and toks[k + 2].text == "=" and toks[k + 3].kind == "ident" and toks[k + 3].text in roots:
            els, end = chain_from(toks, k + 3)
            calls = [e for e in els if e[1] is not None]
            if els and els[-1][1] is not None and els[-1][0] in HANDLE_MAKERS and all(e[1] is not None for e in els) and all(len(e[1]) == 1 and e[1][0].kind == "str" for e in calls if e[0] in HANDLE_MAKERS):
                roots.add(toks[k + 1].text); decl.add(k + 1)
    allowed_roots = FREE_ALLOW | GLOBAL_ROOTS | INJECTED_ROOTS | JS_KEYWORDS   # a declared name is a root only WHERE its declaration is in force (sc.visible), never everywhere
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
            if not member and not is_key and k not in bind and k not in decl and t.text not in allowed_roots and not sc.visible(t.text, k) and t.text not in roots and t.text not in FORBIDDEN_IDENTS:
                add(k, "ROOT-IDENTIFIER", "`%s` is not an identifier a migration may start an expression with (the database handle, the free functions %s, the injected %s, and the script's own bindings): refused, not enumerated" % (t.text, "/".join(sorted(FREE_ALLOW)), "/".join(sorted(INJECTED_ROOTS))))
            if not member and not is_key and k not in bind and k not in decl and sc.kind.get(t.text) == "bad" and sc.visible(t.text, k) and k + 1 < n and toks[k + 1].text in (".", "["):
                add(k, "UNRESOLVED-BINDING", "`%s` is dereferenced, but its initialiser is not something the lint classified as plain data (a literal, DECLARED, a read-only chain): what it holds is unknown, so no member of it may be read or called" % t.text)
            if not t.text.isascii():
                add(k, "NAME-ESCAPE", "an identifier with a non-ASCII character: names must be plain ASCII so that the lint and the shell read the same name")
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
            if calls and calls[-1][0] in HANDLE_MAKERS and not (k >= 3 and toks[k - 1].text == "=" and toks[k - 2].kind == "ident" and toks[k - 3].kind == "ident" and toks[k - 3].text == "const"):
                add(k, "HANDLE-AS-VALUE", "a chain that ends in a handle (%s(...)) is neither called nor bound by `const NAME = ...`" % calls[-1][0])


def is_empty_filter(first):
    """no filter, `{}`, or one that is true for every document (`{ _id: { $exists: true } }`, `{ _id: { $ne: null } }`, `{ $expr: true }`)"""
    compact = "".join(("%s" % (x.text if x.kind != "str" else '"s"')) for x in first)
    return (not first) or (len(first) == 2 and first[0].text == "{" and first[1].text == "}") or bool(re.fullmatch(
        r"\{(?:\"?[\w.$]+\"?:\{\$(?:exists:true|ne:null|gte?:MinKey\(\)|type:\"?\w+\"?)\},?)+\}|\{\$expr:true\}", compact.replace('"s"', "s")))


VALUE_CTORS = {"ObjectId", "ISODate", "NumberLong", "NumberInt", "NumberDecimal", "UUID", "BinData", "Timestamp", "MinKey", "MaxKey", "Date"}


def filter_values_verdict(sl, ctx):
    """None when every VALUE in the filter literal sl (at any depth) is a literal, a value constructor over literals, or a DECLARED member; else the first name that is not. A callback parameter,
    a loop variable that does not iterate DECLARED, a data binding, a call result: the filter would be a literal in shape and bounded in nothing (`{ _id: d._id }` over every document of a cursor)."""
    for idx, t in enumerate(sl):
        if t.kind != "ident": continue
        prev, nxt = (sl[idx - 1] if idx else None), (sl[idx + 1] if idx + 1 < len(sl) else None)
        spread = prev is not None and prev.text == "." and idx >= 3 and sl[idx - 2].text == "." and sl[idx - 3].text == "."
        if prev is not None and prev.text == "." and not spread: continue                       # a member: its root was judged
        if nxt is not None and nxt.text == ":" and prev is not None and prev.text in ("{", ","): continue   # a key
        nm = t.text
        if nm in ("true", "false", "null", "undefined", "NaN", "Infinity", "new"): continue
        if nm in VALUE_CTORS and nxt is not None and nxt.text == "(": continue
        if nm == "DECLARED" or (ctx.sc.kind.get(nm) == "declared" and ctx.sc.visible(nm, ctx.pos.get(id(t), -1))):
            e_ = idx + 1
            while e_ < len(sl):
                if sl[e_].text == "." and e_ + 1 < len(sl) and sl[e_ + 1].kind == "ident": e_ += 2
                elif sl[e_].text == "[" and e_ + 2 < len(sl) and sl[e_ + 1].kind in ("num", "str") and sl[e_ + 2].text == "]": e_ += 3
                else: break
            if ctx.declared_path_ok(sl[idx:e_], FILTER_VALUE_PATHS): continue
            return nm + " (a DECLARED chain that is not a scalar member the module check validates: DECLARED.indexes.<c>[n].name / .unique, DECLARED.schemas.<n>.collection)"
        return nm
    return None


def filter_verdict(sl, ctx):
    """None when the tokens sl are a filter the lint can read and that bounds the operation; else why not.
    A filter is an OBJECT LITERAL with at least one key whose value is not itself the empty object (and not an $and/$or/$nor of empty objects), and whose values (at any depth) are literals or DECLARED members."""
    if not sl or sl[0].kind != "punct" or sl[0].text != "{" or match_paren(sl, 0) != len(sl) - 1:
        return "the filter is not an object literal (an identifier, a call or a member expression is not read: write the filter inline)"
    ents, probs = obj_entries(sl, 1, len(sl) - 1)
    if probs: return "the filter object cannot be resolved: " + probs[0][1]
    bad = filter_values_verdict(sl, ctx)
    if bad is not None: return "the filter takes a value from `%s`, which is not a literal or a DECLARED member (a callback parameter, a loop variable, a binding or a call result): a literal-shaped filter whose value changes per document bounds nothing" % bad
    for key, _ks, vs, ve in ents:
        v = sl[vs:ve]
        if len(v) == 2 and v[0].text == "{" and v[1].text == "}": continue
        if key in ("$and", "$or", "$nor") and v and v[0].text == "[" and match_paren(v, 0) == len(v) - 1:
            empties = [len(v[a:b]) == 2 and v[a].text == "{" and v[b - 1].text == "}" for a, b in split_idx(v, 1, len(v) - 1)]
            if (key == "$or" and any(empties)) or all(empties): continue   # an $or with an empty branch matches everything; an $and/$nor of empty branches bounds nothing
        return None
    return "no key bounds the filter (every value is the empty object): it matches every document"


def command_findings(cmd, sl, ctx):
    """the filters inside a write COMMAND given as an object literal (tokens sl) -> [(rule, message)]; each `q` / `query` / `filter` is judged like the filter of the method form"""
    out = []
    ents, probs = obj_entries(sl, 1, len(sl) - 1)
    if probs: return out   # OBJECT-UNRESOLVED is raised by the object pass
    d = {key: sl[vs:ve] for key, _ks, vs, ve in ents}

    def literal_array(key):
        v = d.get(key)
        if v is None or not v or v[0].text != "[" or match_paren(v, 0) != len(v) - 1: return None
        return [v[a:b] for a, b in split_idx(v, 1, len(v) - 1)]

    def element(e, filter_key):
        if not e or e[0].text != "{" or match_paren(e, 0) != len(e) - 1:
            out.append(("FILTER-UNRESOLVED", "an element of the %s array is not an object literal" % cmd)); return None
        es, ep = obj_entries(e, 1, len(e) - 1)
        if ep: return None
        return {key: e[vs:ve] for key, _ks, vs, ve in es}
    if cmd in ("delete", "update"):
        els = literal_array(cmd + "s")
        if els is None: out.append(("FILTER-UNRESOLVED", "the `%ss` of the %s command is not an array literal: the lint cannot see what it %ss" % (cmd, cmd, cmd))); return out
        for e in els:
            m = element(e, "q")
            if m is None: continue
            why = filter_verdict(m["q"], ctx) if "q" in m else "an element without a `q`"
            if why: out.append(("FILTER-UNRESOLVED", "the %s command: %s" % (cmd, why)))
    elif cmd in ("findAndModify", "findandmodify"):
        why = filter_verdict(d["query"], ctx) if "query" in d else "no `query`: the command takes an arbitrary document"
        if why: out.append(("FILTER-UNRESOLVED", "the findAndModify command: %s" % why))
    elif cmd == "bulkWrite":
        els = literal_array("ops")
        if els is None: out.append(("FILTER-UNRESOLVED", "the `ops` of the bulkWrite command are not an array literal: the lint cannot see what they delete or update")); return out
        for e in els:
            m = element(e, "filter")
            if m is None: continue
            first = e[1].text if len(e) > 1 else ""
            if first in ("update", "delete"):
                why = filter_verdict(m["filter"], ctx) if "filter" in m else "an operation without a `filter`"
                if why: out.append(("FILTER-UNRESOLVED", "the bulkWrite command, %s: %s" % (first, why)))
            elif first != "insert":
                out.append(("UNRECOGNISED-OPERATION", "the bulkWrite command operation %r is not one this lint knows" % first))
    return out


# ---- options and arguments: each argument position of a method the lint allows is read as a LITERAL, as a DECLARED member, or is free data (with the reason it is safe) ----
IDX_SPEC = {"key", "name", "unique", "sparse", "partialFilterExpression", "collation", "hidden", "background"}
IDX_OPTS = IDX_SPEC - {"key"} | {"commitQuorum"}
CREATE_OPTS = {"validator", "validationLevel", "validationAction", "collation", "writeConcern", "comment"}
UPD_OPTS = {"writeConcern", "upsert", "arrayFilters", "collation", "hint", "sort", "projection", "returnDocument", "returnNewDocument", "new", "fields", "maxTimeMS", "let", "comment", "multi"}
DEL_OPTS = {"writeConcern", "collation", "hint", "let", "comment", "sort", "projection", "fields", "maxTimeMS", "justOne"}
INS_OPTS = {"writeConcern", "ordered", "comment"}
BW_OPTS = {"writeConcern", "ordered", "comment", "let"}
AGG_OPTS = {"allowDiskUse", "collation", "hint", "comment", "maxTimeMS", "let", "explain", "readConcern", "batchSize", "cursor"}
# the DECLARED members the module check (mongo-check.sh: SCHEMA, DECLARED-KEYS) validates as a WHOLE for one argument position; any other DECLARED member given as OPTIONS is refused
IDX_SPEC_PATH, IDX_KEY_PATH, SCHEMA_PATH, SCHEMA_NAME_PATH = ["indexes", "*", "*"], ["indexes", "*", "*", "key"], ["schemas", "*"], ["schemas", "*", "collection"]
DECL_OPTS_PATHS = {"createIndex": [IDX_SPEC_PATH], "createIndexes": [IDX_SPEC_PATH], "createCollection": [SCHEMA_PATH]}
# per argument position: "skip" judged by its own rule (filter, pipeline, bulkWrite operations) / "free" free data / "lit" object or array literal or DECLARED member /
# "name" string literal or DECLARED member / "flag" true or false / a set: the OPTIONS object (literal with only these keys and literal values, or a DECLARED member)
METHOD_ARGS = {
    "createIndex": ["keys", IDX_OPTS], "createIndexes": ["keys", IDX_OPTS], "createCollection": ["name", CREATE_OPTS], "aggregate": ["skip", AGG_OPTS],
    "updateOne": ["skip", "doc", UPD_OPTS], "updateMany": ["skip", "doc", UPD_OPTS], "findOneAndUpdate": ["skip", "doc", UPD_OPTS],
    "replaceOne": ["skip", "free", UPD_OPTS], "findOneAndReplace": ["skip", "free", UPD_OPTS],
    "deleteOne": ["skip", DEL_OPTS], "deleteMany": ["skip", DEL_OPTS], "findOneAndDelete": ["skip", DEL_OPTS],
    "insertOne": ["free", INS_OPTS], "insertMany": ["free", INS_OPTS], "insert": ["free", INS_OPTS], "save": ["free", INS_OPTS],
    "bulkWrite": ["skip", BW_OPTS], "update": ["skip", "doc", UPD_OPTS, "flag"], "remove": ["skip", DEL_OPTS],
}
FLAG_OK = {"update", "remove"}   # legacy forms take a boolean where the new ones take an options object
METHOD_CMD = {"createIndex": "createIndexes", "createIndexes": "createIndexes", "createCollection": "create", "drop": "drop", "dropIndex": "dropIndexes", "dropIndexes": "dropIndexes",
              "renameCollection": "renameCollection", "dropDatabase": "dropDatabase", "convertToCapped": "convertToCapped", "reIndex": "reIndex", "insertOne": "insert", "insertMany": "insert",
              "insert": "insert", "updateOne": "update", "updateMany": "update", "update": "update", "replaceOne": "update", "deleteOne": "delete", "deleteMany": "delete", "remove": "delete",
              "findOneAndUpdate": "findAndModify", "findOneAndReplace": "findAndModify", "findOneAndDelete": "findAndModify", "findAndModify": "findAndModify", "aggregate": "aggregate", "bulkWrite": "bulkWrite"}
CMD_ALLOW = {   # command -> (allowed keys, keys whose value is free data, is it a view-capable command)
    "create": ({"create"} | CREATE_OPTS, set(), True),
    "collMod": ({"collMod", "validator", "validationLevel", "validationAction", "index", "writeConcern", "comment"}, set(), True),
    "createIndexes": ({"createIndexes", "indexes", "writeConcern", "commitQuorum", "comment"}, set(), False),
    "dropIndexes": ({"dropIndexes", "index", "writeConcern", "comment"}, set(), False),
    "insert": ({"insert", "documents", "ordered", "writeConcern", "comment"}, {"documents"}, False),
    "update": ({"update", "updates", "ordered", "writeConcern", "comment", "let"}, set(), False),
    "delete": ({"delete", "deletes", "ordered", "writeConcern", "comment", "let"}, set(), False),
    "findAndModify": ({"findAndModify", "findandmodify", "query", "sort", "update", "remove", "new", "upsert", "fields", "writeConcern", "collation", "arrayFilters", "hint", "let", "comment", "maxTimeMS"}, {"sort", "fields"}, False),
    "bulkWrite": ({"bulkWrite", "ops", "nsInfo", "ordered", "writeConcern", "errorsOnly", "comment", "let"}, set(), False),
    "aggregate": ({"aggregate", "pipeline", "cursor", "writeConcern", "allowDiskUse", "collation", "hint", "comment", "maxTimeMS", "let", "explain", "readConcern"}, set(), False),
}
CMD_ALLOW["findandmodify"] = CMD_ALLOW["findAndModify"]


class Ctx:
    """the token list and the Scope: lets a judge tell a DECLARED member chain from any other expression"""

    def __init__(self, toks, sc):
        self.sc, self.pos = sc, {id(t): k for k, t in enumerate(toks)}

    def declared(self, seq):
        return bool(seq) and is_declared_chain(seq, self.pos.get(id(seq[0]), -1), self.sc)

    def declared_path_ok(self, seq, patterns):
        """a DECLARED member that is one of the paths the module check has validated for THIS argument position (`*` matches any one segment)"""
        p = chain_path(seq, self.pos.get(id(seq[0]), -1), self.sc) if seq else None
        return p is not None and any(len(p) == len(q) and all(b == "*" or a == b for a, b in zip(p, q)) for q in patterns)


# the DECLARED members the module check validates for a VALUE under a given key (a value anywhere else that is a DECLARED chain is refused: not by its last token, not by a prefix, by the whole path)
COMMAND_NAME_KEYS = {"collMod", "create", "createIndexes", "dropIndexes", "insert", "update", "delete", "findAndModify", "findandmodify", "bulkWrite", "aggregate"}
VALUE_PATHS = {"validator": [["schemas", "*", "validator"]], "validationLevel": [["schemas", "*", "validationLevel"]], "validationAction": [["schemas", "*", "validationAction"]],
               "name": [["indexes", "*", "*", "name"]], "key": [["indexes", "*", "*", "key"]], "unique": [["indexes", "*", "*", "unique"]], "sparse": [["indexes", "*", "*", "sparse"]],
               "hidden": [["indexes", "*", "*", "hidden"]], "partialFilterExpression": [["indexes", "*", "*", "partialFilterExpression"]], "indexes": [["indexes", "*"]]}
for _k in COMMAND_NAME_KEYS: VALUE_PATHS[_k] = [["schemas", "*", "collection"]]
FILTER_VALUE_PATHS = [["indexes", "*", "*", "name"], ["indexes", "*", "*", "unique"], ["schemas", "*", "collection"]]   # the scalars of the declarative files a filter may compare with
LOOP_PATHS = [["indexes", "*"]]   # the one iterable DECLARED member: the index specs of a collection


def judge_value(sl, ctx, key=None):
    """a value inside an options or command object is a LITERAL (scalar, object, array; `!` and `-` prefixes allowed) or the DECLARED member the module check validates for that key (VALUE_PATHS): never a
    variable, a call, a conditional, or a DECLARED chain that is only the right NAME at the end or the right PREFIX at the start"""
    k = 0
    while k < len(sl) and sl[k].kind == "punct" and sl[k].text in ("!", "-"): k += 1
    v = sl[k:]
    if not v: return False
    if len(v) == 1 and (v[0].kind in ("num", "str") or (v[0].kind == "ident" and v[0].text in ("true", "false", "null", "undefined", "NaN", "Infinity"))): return True
    if v[0].kind == "punct" and v[0].text in ("{", "[") and match_paren(v, 0) == len(v) - 1: return True
    return key in VALUE_PATHS and ctx.declared_path_ok(v, VALUE_PATHS[key])


def judge_options(sl, allow, ctx, what, free=(), view=False, declared_ok=()):
    """-> [(rule, message)]: the options object sl is a DECLARED member the module check validated for this position (declared_ok), or an object literal whose keys are all in `allow` and whose
    values are literals or DECLARED members; validationLevel / validationAction may only be strict / error (or the DECLARED value the module check pins)"""
    if not sl: return []
    if ctx.declared(sl):
        if ctx.declared_path_ok(sl, declared_ok): return []
        return [("OPTIONS-UNRESOLVED", "%s is a DECLARED member the module check has not validated for this position (allowed here: %s): the whole tree, another file's object or a sub-object is not an options object" % (what, ", ".join("DECLARED." + ".".join(q) for q in declared_ok) or "none"))]
    if sl[0].kind != "punct" or sl[0].text != "{" or match_paren(sl, 0) != len(sl) - 1:
        return [("OPTIONS-UNRESOLVED", "%s is neither an object literal nor a DECLARED member (a variable, a call, a spread or a conditional): the keys it carries are not read" % what)]
    ents, probs = obj_entries(sl, 1, len(sl) - 1)
    if probs: return [("OPTIONS-UNRESOLVED", "%s cannot be resolved key by key: %s" % (what, probs[0][1]))]
    out = []
    for key, _ks, vs, ve in ents:
        if key in ("expireAfterSeconds", "bypassDocumentValidation"): continue   # TTL-INDEX / BYPASS-VALIDATION are raised wherever the key is written
        if key in ("validationLevel", "validationAction"):
            strict, staging = ("strict", "moderate") if key == "validationLevel" else ("error", "warn")
            v = sl[vs:ve]
            if len(v) == 1 and v[0].kind == "str" and v[0].text == strict: pass
            elif len(v) == 1 and v[0].kind == "str" and v[0].text == staging:
                out.append(("VALIDATION-RELAXED", "%s: `%s: \"%s\"` relaxes the collection's validation to its staging step (a rollout through moderate / warn is acknowledged with a reason, and must end on \"%s\")" % (what, key, staging, strict)))
            elif not ctx.declared_path_ok(v, VALUE_PATHS[key]):
                out.append(("VALIDATION-OFF", "%s: `%s` is not \"%s\", \"%s\" or the DECLARED value the module check pins (DECLARED.schemas.<name>.%s): off, a misspelling, an unknown string, a variable or any other path means the validation is off or unknown" % (what, key, strict, staging, key)))
        if key == "viewOn" or (view and key == "pipeline"):
            out.append(("VIEW-CREATE", "%s: `%s` makes a VIEW (a window onto another collection of the database): views are not a migration step" % (what, key))); continue
        if key not in allow:
            out.append(("OPTIONS-UNRESOLVED", "%s: the option key `%s` is not on the allowlist (%s)" % (what, key, ", ".join(sorted(allow))))); continue
        if key not in free and not judge_value(sl[vs:ve], ctx, key):
            out.append(("OPTIONS-UNRESOLVED", "%s: the value of `%s` is not a literal or a DECLARED member (a variable, a call, a conditional or a shorthand): what it holds is not read" % (what, key)))
    return out


def method_options(name, parts, ctx):
    """the positional arguments of a method: see METHOD_ARGS"""
    spec, out = METHOD_ARGS[name], []
    if len(parts) > len(spec): out.append(("OPTIONS-UNRESOLVED", "%s() is given %d arguments, more than the lint reads (%d)" % (name, len(parts), len(spec))))
    for n_, (kind, part) in enumerate(zip(spec, parts)):
        what = "argument %d of %s()" % (n_ + 1, name)
        if kind in ("skip", "free"): continue
        if kind == "flag":
            if not (len(part) == 1 and part[0].text in ("true", "false")): out.append(("OPTIONS-UNRESOLVED", "%s is not true or false" % what))
        elif kind == "name":
            if not ((len(part) == 1 and part[0].kind == "str") or ctx.declared_path_ok(part, [SCHEMA_NAME_PATH])): out.append(("OPTIONS-UNRESOLVED", "%s is not a string literal or the `collection` of a declared schema (DECLARED.schemas.<name>.collection)" % what))
        elif kind in ("keys", "doc"):
            lit_ = part and part[0].kind == "punct" and part[0].text in ("{", "[") and match_paren(part, 0) == len(part) - 1
            if not (lit_ or (kind == "keys" and ctx.declared_path_ok(part, [IDX_KEY_PATH]))):
                out.append(("OPTIONS-UNRESOLVED", "%s is not an object or array literal%s" % (what, " or the `key` of a declared index (DECLARED.indexes.<name>[n].key)" if kind == "keys" else "")))
        else:
            if name in FLAG_OK and len(part) == 1 and part[0].text in ("true", "false"): continue
            out += judge_options(part, kind, ctx, what, view=(name == "createCollection"), declared_ok=DECL_OPTS_PATHS.get(name, ()))
    return out


def command_options(cmd, sl, ctx):
    """a write or DDL COMMAND as an object literal (tokens sl): its keys against CMD_ALLOW[cmd], its values as literals or DECLARED members, and the nested specs"""
    if cmd not in CMD_ALLOW: return []
    allow, free, view = CMD_ALLOW[cmd]
    ents, probs = obj_entries(sl, 1, len(sl) - 1)
    if probs: return []
    out = judge_options(sl, allow, ctx, "the %s command" % cmd, free=free, view=view)
    d = {key: sl[vs:ve] for key, _ks, vs, ve in ents}
    if cmd == "collMod" and "index" in d and d["index"] and d["index"][0].text == "{" and match_paren(d["index"], 0) == len(d["index"]) - 1:
        out += judge_options(d["index"], {"name", "keyPattern", "hidden"}, ctx, "the `index` of the collMod command")
    if cmd == "createIndexes":
        v = d.get("indexes")
        if v and v[0].text == "[" and match_paren(v, 0) == len(v) - 1:   # a literal array: every spec is read (a DECLARED member is trusted, any other value was refused above)
            for a, b in split_idx(v, 1, len(v) - 1): out += judge_options(v[a:b], IDX_SPEC, ctx, "an index spec of the createIndexes command")
    if cmd == "update" and "updates" in d and d["updates"] and d["updates"][0].text == "[" and match_paren(d["updates"], 0) == len(d["updates"]) - 1:
        u = d["updates"]
        for a, b in split_idx(u, 1, len(u) - 1):
            e = u[a:b]
            if e and e[0].text == "{" and match_paren(e, 0) == len(e) - 1:
                ee, ep = obj_entries(e, 1, len(e) - 1)
                if not ep:
                    for key, _ks, vs, ve in ee:
                        if key == "u" and not (e[vs:ve] and (e[vs].text in ("{", "[") and match_paren(e[vs:ve], 0) == ve - vs - 1)): out.append(("OPTIONS-UNRESOLVED", "the `u` of an update command element is not an object or array literal"))
                        elif key not in ("q", "u", "multi", "upsert", "collation", "arrayFilters", "hint", "c"): out.append(("OPTIONS-UNRESOLVED", "the update command element key `%s` is not on the allowlist" % key))
    return out


def effective_commands(name, toks, i, parts, keyset):
    """the EFFECTIVE command(s) of a call, ONE normalisation for every check: the method name (createIndex is a createIndexes), the string form `runCommand("createIndexes", ...)` and the first key of the object
    form: a check that asks `"collMod" in effs` sees all three spellings"""
    eff = set()
    if i > 0 and toks[i - 1].text == "." and name in METHOD_CMD: eff.add(METHOD_CMD[name])
    if name in ("runCommand", "adminCommand") and parts:
        f = parts[0]
        if len(f) == 1 and f[0].kind == "str": eff.add(f[0].text)
        elif f and f[0].text == "{" and match_paren(f, 0) == len(f) - 1:
            e, _p = obj_entries(f, 1, len(f) - 1)
            if e: eff.add(e[0][0])
    return eff


# every rule below inspects a COMMAND: the selftest generates the method / object / string spellings of each (a rule added here and not given a row there fails the selftest)
COMMAND_RULES = ("BACKGROUND-OPTION", "UNIQUE-INDEX-ON-EXISTING", "TTL-INDEX", "COLLMOD-VALIDATOR-NO-STAGING", "DROP-COLLECTION", "DROP-DATABASE", "DROP-ALL-INDEXES", "RENAME-COLLECTION",
                 "CONVERT-TO-CAPPED", "REINDEX", "WRITE-WITHOUT-CONCERN", "FILTER-UNRESOLVED", "AGG-WRITE-STAGE", "VIEW-CREATE", "OPTIONS-UNRESOLVED", "SERVER-JS", "ROLE-USER-CHANGE", "SERVER-ADMIN", "VALIDATION-RELAXED", "VALIDATION-OFF", "BYPASS-VALIDATION", "WRITE-CONCERN-WEAK", "WRITE-IN-LOOP")


WRITE_LOOP_CALLS = WRITE_FNS | ROLE_FNS | {"runCommand", "adminCommand", "createIndex", "createIndexes", "createCollection", "dropIndex", "dropIndexes", "drop", "dropDatabase", "renameCollection",
                                           "convertToCapped", "reIndex", "hideIndex", "unhideIndex", "bulkWrite", "findAndModify"}


def loops_pass(toks, add, ctx):
    """WRITE-IN-LOOP: a write inside a callback (any arrow function: forEach / map / filter / reduce / some / every ...), inside a `for...of` / `for...in` over anything that is not a DECLARED
    member, inside a `while` or `do` body, runs once per ROW of whatever it loops over: a per-document `deleteOne` / `updateOne` / `insertOne` empties, rewrites or duplicates a collection with a
    filter that is bounded in shape and in nothing else. The only loop that may write is `for (const i of DECLARED....)`: its iterations are fixed by the declarative files."""
    n, ranges = len(toks), []
    for k, t in enumerate(toks):
        if t.kind == "punct" and t.text == "=" and k + 1 < n and toks[k + 1].kind == "punct" and toks[k + 1].text == ">":
            ranges.append((k + 2, arrow_body_end(toks, k + 2), "a callback (an arrow function)"))
        if t.kind != "ident" or (k > 0 and toks[k - 1].text == "."): continue
        if t.text == "for" and k + 1 < n and toks[k + 1].text == "(":
            cl = match_paren(toks, k + 1)
            if cl < 0: continue
            j = k + 2
            decl = toks[j].text in ("const", "let", "var") if j < n else False
            of = next((m for m in range(k + 2, cl) if toks[m].kind == "ident" and toks[m].text == "of"), None)
            if decl and of is not None and ctx.declared_path_ok(toks[of + 1:cl], LOOP_PATHS): continue   # the one loop that may write
            ranges.append((cl + 1, arrow_body_end(toks, cl + 1), "a `for` loop over something that is not a DECLARED member"))
        elif t.text == "while" and k + 1 < n and toks[k + 1].text == "(":
            cl = match_paren(toks, k + 1)
            if cl > 0: ranges.append((cl + 1, arrow_body_end(toks, cl + 1), "a `while` loop"))
        elif t.text == "do":
            ranges.append((k + 1, arrow_body_end(toks, k + 1), "a `do` loop"))
    for i, t in enumerate(toks):
        if t.kind == "ident" and t.text in WRITE_LOOP_CALLS and i > 0 and toks[i - 1].text == "." and i + 1 < n and toks[i + 1].text == "(":
            for s_, e_, why in ranges:
                if s_ <= i <= e_:
                    add(i, "WRITE-IN-LOOP", "%s() inside %s: it runs once per row of what is looped over (a per-document write empties, rewrites or duplicates a collection); the only loop that may write is `for (const i of DECLARED....)`" % (t.text, why)); break


def object_pass(toks, add):
    """every object literal of the script: a duplicate key, a computed key, a spread, a getter/setter/method or a `__proto__` key is OBJECT-UNRESOLVED; a key with an escape or a
    non-ASCII character is NAME-ESCAPE; so is a string in `x["..."]` that holds one. The lint interprets keys by their text, the shell by what they evaluate to."""
    n = len(toks)
    for k, t in enumerate(toks):
        if t.kind == "punct" and t.text == "[" and k + 2 < n and toks[k + 1].kind == "str" and toks[k + 1].esc and toks[k + 2].text == "]" and k > 0 \
                and (toks[k - 1].kind == "ident" or toks[k - 1].text in (")", "]")):
            add(k + 1, "NAME-ESCAPE", "a member named by a string with an escape or a non-ASCII character (`x[\"\\x64rop\"]` is `x.drop`): names must be plain ASCII")
        if not is_object_start(toks, k): continue
        cl = match_paren(toks, k)
        if cl < 0: continue
        ents, probs = obj_entries(toks, k + 1, cl)
        for ix, msg in probs: add(ix, "OBJECT-UNRESOLVED", msg)
        for key, ks, _vs, _ve in ents:
            if key == "expireAfterSeconds":
                add(ks, "TTL-INDEX", "expireAfterSeconds makes the server DELETE documents older than the limit, in the background and in bulk: a TTL index is not a migration step")
            if key == "bypassDocumentValidation":
                add(ks, "BYPASS-VALIDATION", "bypassDocumentValidation asks the server to skip the collection's validator: a migration must not ask for it (the migrator role lacks the action, and the lint refuses the request)")
            if key == "writeConcern":
                wv = toks[_vs:_ve]
                if wv and wv[0].text == "{" and match_paren(wv, 0) == len(wv) - 1:
                    went, wprobs = obj_entries(wv, 1, len(wv) - 1)
                    for wk, _wks, wvs, wve in went:
                        if wk == "w" and len(wv[wvs:wve]) == 1 and wv[wvs:wve][0].text.strip("\"'") in ("0", "1"):
                            add(ks, "WRITE-CONCERN-WEAK", "writeConcern w:%s in an options object: acknowledged by the primary alone (or not at all), a failover can roll it back" % wv[wvs:wve][0].text)
            if toks[ks].kind == "str" and toks[ks].esc:
                add(ks, "NAME-ESCAPE", "the object key %r was written with an escape or a non-ASCII character: names must be plain ASCII" % key)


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
    addc = lambda i_, rule_, msg_: add(rule_, i_, msg_)
    sc = scope_pass(toks, addc, aliases, declared_names(toks)[1])
    assignments(toks, addc, sc, aliases)
    object_pass(toks, addc)
    ctx = Ctx(toks, sc)
    loops_pass(toks, addc, ctx)
    closed_world(toks, addc, SAFE_METHODS | WRITE_FNS | ROLE_FNS | ADMIN_CMDS | {"createUser"}, sc)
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
        effs = effective_commands(name, toks, i, parts, keyset)
        if name in METHOD_ARGS and i > 0 and toks[i - 1].text == ".":
            for fr, fm in method_options(name, parts, ctx): add(fr, i, fm)
        if "createIndexes" in effs:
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
                    if len(parts) >= 2:
                        # runCommand("name", options) runs { name: <collection>, ...options } (seen on mongosh 8.0.34: the options are MERGED into the command): build that object and judge it by the object-form path
                        p1 = parts[1]
                        if not p1 or p1[0].text != "{" or match_paren(p1, 0) != len(p1) - 1:
                            add("DYNAMIC-COMMAND", i, "the options of runCommand(\"%s\", options) are not an object literal: they are merged into the command, and the lint cannot see what they hold" % cmd)
                        else:
                            ln_ = toks[i].line
                            eq = [Tok("punct", "{", ln_), Tok("ident", cmd, ln_), Tok("punct", ":", ln_), Tok("str", "c", ln_), Tok("punct", ",", ln_)] + p1[1:-1] + [Tok("punct", "}", ln_)]
                            sents, sprobs = obj_entries(eq, 1, len(eq) - 1)
                            if sprobs:
                                add("DYNAMIC-COMMAND", i, "the options of runCommand(\"%s\", options) cannot be resolved key by key: %s" % (cmd, sprobs[0][1]))
                            else:
                                for fr, fm in command_findings(cmd, eq, ctx): add(fr, i, fm)
                                for fr, fm in command_options(cmd, eq, ctx): add(fr, i, fm)
                                if cmd in ("aggregate",):
                                    spv = next((eq[a:b] for key, _ks, a, b in sents if key == "pipeline"), None)
                                    if spv is None or not spv or spv[0].text != "[" or match_paren(spv, 0) != len(spv) - 1:
                                        add("AGG-WRITE-STAGE", i, "the pipeline of the aggregate command is not an array literal: the lint cannot see a $out or $merge stage in it")
                else:
                    cmd = next((k for k, dpt, _ in allkeys if dpt <= 1), None)
                    if not first_ or first_[0].text != "{" or cmd is None or match_paren(first_, 0) != len(first_) - 1:
                        add("DYNAMIC-COMMAND", i, "a command that is not a literal string or an object literal with a literal first key: the lint cannot tell which command runs")
                    else:
                        cents, cprobs = obj_entries(first_, 1, len(first_) - 1)
                        if cprobs or not cents:
                            add("DYNAMIC-COMMAND", i, "a command object the lint cannot resolve key by key: %s" % (cprobs[0][1] if cprobs else "it is empty"))
                        else:
                            cmd = cents[0][0]
                            cv = first_[cents[0][2]:cents[0][3]]
                            if len(cv) == 1 and cv[0].kind == "str" and cv[0].esc:
                                add("NAME-ESCAPE", i, "the collection named by the command was written with an escape or a non-ASCII character")
                            for fr, fm in command_findings(cmd, first_, ctx): add(fr, i, fm)
                            for fr, fm in command_options(cmd, first_, ctx): add(fr, i, fm)
                            if cmd == "aggregate":
                                pv = next((first_[a:b] for key, _ks, a, b in cents if key == "pipeline"), None)
                                if pv is None or not pv or pv[0].text != "[" or match_paren(pv, 0) != len(pv) - 1:
                                    add("AGG-WRITE-STAGE", i, "the pipeline of the aggregate command is not an array literal: the lint cannot see a $out or $merge stage in it")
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
                if cmd in ("insert", "update", "delete", "findAndModify", "findandmodify", "bulkWrite") and "writeConcern" not in top:
                    add("WRITE-WITHOUT-CONCERN", i, "%s command without a writeConcern: the deployment default decides, and it depends on the topology" % cmd)
            if "collMod" in effs:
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
        if name in NAME_CALLS:
            for pt in parts:
                if len(pt) == 1 and pt[0].kind == "str" and pt[0].esc:
                    add("NAME-ESCAPE", i, "%s() is given a name written with an escape or a non-ASCII character (`\"\\x64rop\"` is `drop`): names must be plain ASCII so the lint reads what the shell runs" % name)
        if name in FILTER_METHODS and i > 0 and toks[i - 1].text == ".":
            why_ = filter_verdict(parts[0] if parts else [], ctx)
            if why_: add("FILTER-UNRESOLVED", i, "%s: %s" % (name, why_))
        if name == "findAndModify" and i > 0 and toks[i - 1].text == ".":
            f0 = parts[0] if parts else []
            if not f0 or f0[0].text != "{" or match_paren(f0, 0) != len(f0) - 1: add("FILTER-UNRESOLVED", i, "findAndModify: the argument is not an object literal")
            else:
                for fr, fm in command_findings("findAndModify", f0, ctx): add(fr, i, fm)
        if name == "aggregate" and i > 0 and toks[i - 1].text == "." and parts:
            p0 = parts[0]
            if not p0 or p0[0].text != "[" or match_paren(p0, 0) != len(p0) - 1:
                add("AGG-WRITE-STAGE", i, "the pipeline of aggregate() is not an array literal: the lint cannot see a $out or $merge stage in it")
            # aggregate(pipeline, options): mongosh turns the option `out` into an $out stage (seen: it created the collection)
            if len(parts) >= 2:
                p1 = parts[1]
                oents, oprobs = obj_entries(p1, 1, len(p1) - 1) if p1 and p1[0].text == "{" and match_paren(p1, 0) == len(p1) - 1 else (None, None)
                if oents is None or oprobs:
                    add("AGG-WRITE-STAGE", i, "the options of aggregate() are not an object literal the lint can read: the option `out` writes a collection")
                elif any(key in ("out", "$out", "merge", "$merge") for key, _ks, _vs, _ve in oents):
                    add("AGG-WRITE-STAGE", i, "the aggregate option `out` writes the result into a collection (an $out stage in disguise)")
        if name == "convertToCapped":
            add("CONVERT-TO-CAPPED", i, "convertToCapped deletes every document past the cap")
        if name == "reIndex":
            add("REINDEX", i, "reIndex rebuilds every index of the collection (it blocks the collection)")
        if "createIndexes" in effs:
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
                    if len(ek) != 1 or match_paren(el, 0) != len(el) - 1:
                        add("BULKWRITE-UNRESOLVED", i, "a bulkWrite operation must be an object literal with exactly ONE key, the operation name: more keys are not judged"); continue
                    op = ek[0][0]
                    if op not in ("insertOne", "insertMany", "updateOne", "updateMany", "deleteOne", "deleteMany", "replaceOne"):
                        add("UNRECOGNISED-OPERATION", i, "the bulkWrite operation %s is not one this lint knows" % op); continue
                    if op in ("updateOne", "updateMany", "deleteOne", "deleteMany", "replaceOne"):
                        body_ = value_after(el, ek[0][2])
                        if not body_ or body_[0].text != "{" or match_paren(body_, 0) != len(body_) - 1:
                            add("BULKWRITE-UNRESOLVED", i, "the body of the bulkWrite operation %s is not an object literal: the lint cannot see its filter" % op); continue
                        fk = [x for x in keys_of(body_) if x[0] == "filter" and x[1] <= 1]
                        if fk:
                            why_ = filter_verdict(value_after(body_, fk[0][2]), ctx)
                            if why_: add("FILTER-UNRESOLVED", i, "bulkWrite %s: %s" % (op, why_))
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
                    if len(v) == 1 and v[0].text == "majority" and not any(x[0] == "wtimeout" for x in wk):
                        add("WRITE-CONCERN-NO-TIMEOUT", i, "writeConcern majority without wtimeout waits for the majority without bound when a member is down")
    # suppressions: one rule on ONE statement; counted, listed, and an unused one is a finding
    allows, dead = [], []   # allows: [rule, statement id, line, reason, used]; dead: suppressions of an unsuppressible rule (they silence nothing)
    for ln, text, before in comments:
        m = ALLOW.search(text)
        if not m:
            continue
        rule, reason = m.group(1), m.group(2).strip().rstrip("*/").strip()
        if rule not in RULES:
            out.append(("UNKNOWN-RULE", path, ln, "suppression names an unknown rule %r" % rule)); continue
        if len(reason) < MIN_REASON:
            out.append(("NO-REASON", path, ln, "a suppression needs a reason of at least %d characters; it suppresses nothing" % MIN_REASON)); continue
        ti = None
        if before:
            same = [k for k, t in enumerate(toks) if t.line == ln]
            ti = same[-1] if same else None
        else:
            nxt = [k for k, t in enumerate(toks) if t.line > ln]
            ti = nxt[0] if nxt else None
        sid_ = stmt_start(ti) if ti is not None else None
        if rule in UNSUPPRESSIBLE:
            out.append(("BAD-SUPPRESSION", path, ln, "%s cannot be suppressed (it could execute code, hide code, reach outside the database or destroy or alter data in bulk): fix the script" % rule))
            dead.append((rule, sid_, ln)); continue
        allows.append([rule, sid_, ln, reason, False])
    for rule, line, sid, reason in found:
        hit = next((a for a in allows if a[0] == rule and a[1] == sid), None)
        if hit:
            hit[4] = True; SUPP.append((rule, path, hit[2], hit[3])); continue
        out.append((rule, path, line, reason))
    for rule, sid_, ln in dead:
        if not any(f[0] == rule and f[2] == sid_ for f in found):
            out.append(("UNUSED-SUPPRESSION", path, ln, "this suppression of %s matches no finding on its statement: remove it" % rule))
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
