"""sqlite-policy-mutants.py: the permanent detector-level mutations for the migration policy (data only; read by sqlite-behaviour-test.py).

Each entry: (id, file under the unit, OLD, NEW, KILL_ROW). OLD must occur exactly once in the file and the edit must change it; the mutated
copy must still run the driver to a normal verdict; the KILL_ROW (a row of sqlite-policy-driver.py) must then turn DIFF. A mutant that is
not caught is a failure naming it. Anchors are literal source text, so a rename in the policy turns the owning entry red until it is updated."""
B = "sqlite/bootstrap/migrate_policy.py"
M = "sqlite/bootstrap/migrate.py"
ALLOW_ANCHOR = '"SQLITE_ALTER_TABLE", "SQLITE_SELECT"'

MUTANTS = [
    # lexical / text rules (class A)
    ("bom-rule-off", B, 'if "\\ufeff" in text: probs.append("BOM', 'if False: probs.append("BOM', "s-bom"),
    ("nul-not-control", B, r"[\x00-\x08\x0b\x0e-\x1f\x7f-\x9f\u2028\u2029]", r"[\x01-\x08\x0b\x0e-\x1f\x7f-\x9f\u2028\u2029]", "s-nul"),
    ("c1-not-control", B, r"\x7f-\x9f", r"\x7f-\x84\x86-\x9f", "s-c1-control"),
    ("lone-cr-off", B, r'r"\r(?!\n)"', r'r"\rX(?!\n)"', "s-lone-cr"),
    ("unterminated-comment-unreported", B, 'probs.append("line %d: unterminated /* comment', '[].append("line %d: unterminated /* comment', "s-unterminated-comment"),
    ("unterminated-string-unreported", B, 'probs.append("line %d: unterminated %s"', '[].append("line %d: unterminated %s"', "s-unterminated-string"),
    ("illegal-character-accepted", B, 'if k == "b": probs.append("LEXICAL', 'if k == "bX": probs.append("LEXICAL', "s-illegal-char"),
    ("engine-lexer-crosscheck-off", B, 'raise ValueError("lexer disagreement', '(lambda *a: None)("lexer disagreement', "s-split-engine-disagreement"),
    ("bad-utf8-accepted", M, '    except UnicodeDecodeError as e: return ["ENCODING: not valid UTF-8 (%s)" % e]\n    return validate_file(text)',
     '    except UnicodeDecodeError as e: return []\n    return validate_file(text)', "s-bad-utf8"),
    ("empty-file-accepted", M, "if not real and not tp:", "if False:", "s-empty-file"),
    # closed world (class B): the head allowlist
    ("unknown-head-accepted", M, 'return f, "UNKNOWN-STATEMENT", ', 'return f, None, "" if 1 else ', "s-unknown-head"),
    ("temp-object-accepted", M, 'if w[1] in ("TEMP", "TEMPORARY"): return f, "TEMP-OBJECT"', 'if w[1] in ("TEMPX",): return f, "TEMP-OBJECT"', "s-temp-table"),
    ("virtual-table-accepted", M, 'if w[1] == "VIRTUAL":', 'if w[1] == "VIRTUALX":', "s-virtual"),
    ("bare-select-accepted", M, 'elif f in ("SELECT", "VALUES"):', 'elif f in ("SELECTX", "VALUES"):', "s-select"),
    ("with-select-accepted", M, 'elif depth == 0 and t[0] == "w" and t[1].upper() == "SELECT": break\n        return "SELECT", "SELECT",',
     'elif depth == 0 and t[0] == "w" and t[1].upper() == "SELECT": break\n        return "INSERT", None,', "s-with-select"),
    ("analyze-reindex-accepted", M, 'elif f in ("ANALYZE", "REINDEX"):', 'elif f in ("ANALYZEX", "REINDEX"):', "s-analyze"),
    ("explain-accepted", M, 'elif f == "EXPLAIN":', 'elif f == "EXPLAINX":', "s-explain"),
    ("ledger-name-accepted", M, "t[1].lower() in LEDGER_TABLES or", "t[1].lower() in () or", "s-ledger-update"),
    ("ledger-quoted-name-accepted", M, 'if t[0] in ("w", "i") and (t[1].lower() in LEDGER_TABLES', 'if t[0] in ("w",) and (t[1].lower() in LEDGER_TABLES', "s-ledger-quoted"),
    ("sqlite-internal-name-accepted", M, 't[1].lower().startswith("sqlite_")', 't[1].lower().startswith("sqlite_x_")', "s-sqlite-internal-name"),
    ("denied-function-accepted", M, "t[1].lower() in FUNC_DENY_STATIC", "t[1].lower() in ()", "s-function-in-trigger-body"),
    ("denied-function-quoted-accepted", M, 'if t[0] in ("w", "i") and t[1].lower() in FUNC_DENY_STATIC', 'if t[0] in ("w",) and t[1].lower() in FUNC_DENY_STATIC', "s-function-quoted-writefile"),
    ("load-extension-quoted-accepted", M, 'if any(t[0] in ("w", "i") and t[1].lower() == "load_extension"', 'if any(t[0] in ("w",) and t[1].lower() == "load_extension"', "s-function-quoted-load-extension"),
    # suppressions
    ("suppress-unknown-rule-accepted", M, "elif m.group(1) not in P.SUPPRESSIBLE:", "elif False:", "s-suppress-unknown-rule"),
    ("suppress-unused-accepted", M, "elif m.group(1) != rule:", "elif False:", "s-suppress-unused"),
    ("suppress-without-reason-accepted", M, r"([A-Z-]+)\s+(\S.*?)\s*\Z", r"([A-Z-]+)\s*(.*?)\s*\Z", "s-suppress-no-reason"),
    ("suppress-dangling-accepted", M, 'if "policy-allow" in c[1]:', "if False:", "s-suppress-after-last-statement"),
    ("suppress-not-alone-accepted", M, "elif text[ls:st.start + pos].strip():", "elif False:", "s-suppress-not-alone-on-line"),
    ("suppress-after-start-accepted", M, "if (kind, ctext, pos) in st.later:", "if False:", "s-suppress-after-statement-start"),
    ("suppress-sticky-over-statements", M, "sup = _suppression(text, stm, rule, probs)", 'sup = _suppression(text, stm, rule, probs) or globals().get("_sticky"); globals()["_sticky"] = sup',
     "s-suppress-covers-one-statement"),
    ("suppress-not-counted", M, "bool(sup)", "False", "s-suppress-counted-in-plan"),
    # the engine guard (primary control)
    ("guard-allows-pragma", B, ALLOW_ANCHOR, '"SQLITE_ALTER_TABLE", "SQLITE_PRAGMA", "SQLITE_SELECT"', "g-pragma"),
    ("guard-allows-transaction", B, ALLOW_ANCHOR, '"SQLITE_ALTER_TABLE", "SQLITE_TRANSACTION", "SQLITE_SELECT"', "g-commit"),
    ("guard-allows-savepoint", B, ALLOW_ANCHOR, '"SQLITE_ALTER_TABLE", "SQLITE_SAVEPOINT", "SQLITE_SELECT"', "g-savepoint"),
    ("guard-allows-attach", B, ALLOW_ANCHOR, '"SQLITE_ALTER_TABLE", "SQLITE_ATTACH", "SQLITE_SELECT"', "g-attach"),
    ("guard-allows-temp-table", B, ALLOW_ANCHOR, '"SQLITE_ALTER_TABLE", "SQLITE_CREATE_TEMP_TABLE", "SQLITE_SELECT"', "g-create-temp-table"),
    ("guard-allows-virtual-table", B, ALLOW_ANCHOR, '"SQLITE_ALTER_TABLE", "SQLITE_CREATE_VTABLE", "SQLITE_SELECT"', "g-create-virtual-table"),
    ("guard-allows-analyze", B, ALLOW_ANCHOR, '"SQLITE_ALTER_TABLE", "SQLITE_ANALYZE", "SQLITE_SELECT"', "g-analyze"),
    ("guard-allows-reindex", B, ALLOW_ANCHOR, '"SQLITE_ALTER_TABLE", "SQLITE_REINDEX", "SQLITE_SELECT"', "g-reindex"),
    ("guard-allows-ledger-writes", B, "if t in LEDGER_NAMES: return self._no(", "if False: return self._no(", "g-ledger-insert"),
    ("guard-allows-sqlite-writes-in-dml", B, "and self.head not in BOOKKEEPING:", "and False:", "g-sqlite-sequence-write-in-dml"),
    ("guard-allows-any-function", B, "if f in FUNC_ALLOW or (", "if True or (", "g-load-extension"),
    ("guard-allows-internal-function-anywhere", B, "(f in FUNC_INTERNAL and self.head in DDL)", "(f in FUNC_INTERNAL and True)", "g-internal-function-outside-ddl"),
    # a DROP of the ledger is refused twice (the DELETE it issues on the table, and the DROP itself): the mutation removes both
    ("guard-allows-ledger-drop", B, ('((a1 or "").lower() in LEDGER_NAMES or', "if t in LEDGER_NAMES: return self._no("), ('((a1 or "").lower() in () or', "if False: return self._no("), "g-ledger-drop"),
    ("guard-allows-ledger-alter", B, 'or (a2 or "").lower() in LEDGER_NAMES):', 'or (a2 or "").lower() in ()):', "g-ledger-alter"),
    ("guard-ignores-suppression", B, "if action in ALLOW or action in self.extra:", "if action in ALLOW:", "g-analyze-suppressed"),
    ("guard-refuses-create-index-reindex", B, 'getattr(sqlite3, "SQLITE_REINDEX", -1) and self.head == "CREATE":', 'getattr(sqlite3, "SQLITE_REINDEX", -1) and self.head == "CREATEX":', "g-create-index-ok"),
    ("guard-refuses-alter-quick-check", B, 'and a1 == "quick_check":', 'and a1 == "quick_checkX":', "g-alter-add-column-ok"),
    # the apply step on the exact bytes
    ("apply-time-validation-off", M, '    if problems: raise SystemExit("migrate: %s: %s" % (name, problems[0]))', '    if False: raise SystemExit("migrate: %s: %s" % (name, problems[0]))', "a-apply-time-validation"),
    ("no-rollback-on-failure", M, '        try: conn.execute("ROLLBACK")\n        except sqlite3.Error: pass\n        raise SystemExit("migrate: %s failed and was rolled back',
     '        try: conn.execute("SELECT 1")\n        except sqlite3.Error: pass\n        raise SystemExit("migrate: %s failed and was rolled back', "a-failing-second-statement-rolls-back-first-and-ledger"),
    ("guard-not-installed", M, "conn.set_authorizer(guard)", "pass", "a-engine-guard-reported"),
    # the database path, the pragma file, the connection
    ("empty-path-accepted", B, "if not p or not p.strip(): return", "if False: return", "p-empty"),
    ("nul-path-accepted", B, 'if "\\x00" in p: return', "if False: return", "p-nul"),
    ("memory-path-accepted", B, 'if p == ":memory:" or', "if False or", "p-memory"),
    ("uri-path-accepted", B, 'or p.lower().startswith("file:"):', "or False:", "p-uri"),
    ("uri-path-case-sensitive", B, 'p.lower().startswith("file:")', 'p.startswith("file:")', "p-uri-upper"),
    ("directory-path-accepted", B, "and not os.path.isfile(p): return", "and False: return", "p-directory"),
    ("missing-parent-accepted", B, "if not os.path.isdir(os.path.dirname(os.path.abspath(p))): return", "if False: return", "p-parent-missing"),
    ("pragma-file-allows-writable-schema", B, '"trusted_schema": lambda v: v == "OFF",', '"trusted_schema": lambda v: v == "OFF", "writable_schema": lambda v: True,', "pr-writable-schema"),
    ("pragma-file-finds-a-pragma-anywhere", B, 're.fullmatch(r"PRAGMA', 're.search(r"PRAGMA', "pr-attach-then-pragma"),
    ("pragma-file-values-unchecked", B, "if not PRAGMA_OK[name](val): return", "if False: return", "pr-foreign-keys-off"),
    ("defensive-off", B, '("DEFENSIVE on", lambda: conn.setconfig(sqlite3.SQLITE_DBCONFIG_DEFENSIVE, True)),', "", "h-defensive-blocks-writable-schema"),
    ("attach-limit-raised", B, "conn.setlimit(sqlite3.SQLITE_LIMIT_ATTACHED, 0)", "conn.setlimit(sqlite3.SQLITE_LIMIT_ATTACHED, 10)", "h-attach-limit-zero"),
    ("load-extension-left-enabled", B, "conn.enable_load_extension(False)", "conn.enable_load_extension(True)", "h-load-extension-disabled"),
    # the migrations directory
    ("strays-ignored", M, 'if f == "README.md" and os.path.isfile(full): continue', 'if f == "README.md" or not f.endswith(".sql"): continue', "d-stray-upper-case-sql"),
    ("newline-name-accepted", M, "NAME.fullmatch(f)", "NAME.match(f)", "d-stray-newline-name"),
    ("non-regular-file-accepted", M, "if os.path.islink(full) or not os.path.isfile(full): raise SystemExit(", "if False: raise SystemExit(", "d-directory-named-like-a-migration"),
    ("empty-directory-accepted", M, 'if not found: raise SystemExit("migrate: no migration files', 'if False: raise SystemExit("migrate: no migration files', "d-empty"),
    ("missing-directory-is-a-refusal", M, 'raise SelfError("migrate: the migrations directory', 'raise SystemExit("migrate: the migrations directory', "d-missing-directory"),
    # exit codes
    ("self-error-exits-1", M, "print(e.code, file=sys.stderr); sys.exit(2)", "print(e.code, file=sys.stderr); sys.exit(1)", "x-empty-db-path-is-2"),
    ("path-check-off", M, 'if bad: raise SelfError("migrate: %s" % bad)', 'if False: raise SelfError("migrate: %s" % bad)', "x-empty-db-path-is-2"),
    ("pragma-file-error-is-a-refusal", M, 'raise SelfError("migrate: pragma file %s: %s" % (path, bad))', 'raise SystemExit("migrate: pragma file %s: %s" % (path, bad))', "x-pragma-file-attach-is-2"),
]
# a no-op edit that applies: the harness must report it SURVIVED (the permanent self-check that a surviving mutant is seen as one)
NOOP = ("noop-edit", M, "P = _load_policy()", "P = _load_policy()  ", "s-bom")
