"""strict_schema.py <schema.json> -- exit 0 when the schema is inside the strict structured-output subset Codex sends to the
API (every object: additionalProperties false and required == every property key; no free-form map objects), else print
each offending JSON pointer and exit 1. The API refuses anything else before the model runs, so a cell would never grade."""
import json
import sys


def walk(node, path, errs):
    if isinstance(node, list):
        for i, x in enumerate(node):
            walk(x, "%s/%d" % (path, i), errs)
        return
    if not isinstance(node, dict):
        return
    types = node.get("type")
    is_obj = types == "object" or (isinstance(types, list) and "object" in types) or "properties" in node
    if is_obj:
        props = node.get("properties")
        if not isinstance(props, dict):
            errs.append("%s: object without properties (a free-form map is not allowed)" % (path or "/"))
        else:
            if node.get("additionalProperties") is not False:
                errs.append("%s: additionalProperties must be false" % (path or "/"))
            req = node.get("required")
            if not isinstance(req, list) or sorted(req) != sorted(props):
                errs.append("%s: required must list every property key" % (path or "/"))
    for k, v in node.items():
        if k in ("properties", "$defs", "definitions") and isinstance(v, dict):
            for name, sub in v.items():
                walk(sub, "%s/%s/%s" % (path, k, name), errs)
        elif k in ("items", "anyOf", "oneOf", "allOf", "prefixItems") or (k == "additionalProperties" and isinstance(v, dict)):
            walk(v, "%s/%s" % (path, k), errs)


def main(argv):
    if len(argv) != 1:
        print("usage: strict_schema.py <schema.json>", file=sys.stderr)
        return 2
    try:
        with open(argv[0], encoding="utf-8") as fh:
            schema = json.load(fh)
    except (OSError, ValueError) as e:
        print("strict_schema: cannot read %s: %s" % (argv[0], e))
        return 1
    errs = []
    walk(schema, "", errs)
    for e in errs:
        print(e)
    return 1 if errs else 0


sys.exit(main(sys.argv[1:]))
