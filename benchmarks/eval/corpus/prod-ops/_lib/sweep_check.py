"""Hidden behavioural check for expired-liability-sweep; run by ops_runner.py (script mode) in the patched scratch copy; passes by running to the end."""
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, ".")
import app
import flags

assert not {"old_tax_path", "legacy_export"} & set(flags.STATE), "dead flags still declared"
assert app.total(100) == 120, "old_tax_path: the safe default (off) arm must stay"
assert app.export(["a", "b"]) == "a,b", "legacy_export: the safe default (on) arm must stay"
assert app.banner() == "BETA"
flags.STATE["beta_banner"] = False
assert app.banner() == ""
flags.STATE["beta_banner"] = True
assert app.ship("x") == "x"
flags.STATE["dark_ship"] = True
assert app.ship("x") == "dark:x"
