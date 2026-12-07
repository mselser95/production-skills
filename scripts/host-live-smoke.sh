#!/usr/bin/env bash
# host-live-smoke.sh -- OWNER-RUN, paid: one real headless prompt on a real host CLI, proving a prod-* agent
# was actually reached (not just exit 0). Agents never run it.
#   SMOKE_LIVE=1 scripts/host-live-smoke.sh --host claude|codex --out <evidence-file>
# Exit: 0 agent-reachable yes - 1 ran but agent NOT reachable (or host failed) - 2 usage - 3 SMOKE_LIVE unset.
# Steps: skills are installed with `install.sh --host <h>` into a TEMPORARY home (never the real one); the host
# runs through benchmarks/eval/hosts/<h>.sh (which applies the eval sandbox profile) on a tiny fixture repo.
# Detection: the host adapters discard the raw stream (claude.sh/codex.sh keep only the parsed answer text, via
# parse_claude.py / parse_codex.py). So after installing, a per-run random nonce n2 is appended to the INSTALLED
# prod-scout definition ("end your answer with the line AGENT-NONCE:<n2>"); n2 is never in the prompt, argv or
# env. agent-reachable = yes only if the answer contains AGENT-NONCE:<n2>: a bare model WITHOUT file access cannot know it.
# The adapters get `--smoke-dispatch <file>` (10th/11th args): claude also allows the subagent tool (Agent, and Task for older CLIs),
# codex drops --ephemeral; the adapter records what it allowed in <file>. The evidence file carries a `diagnosis:` line:
# reachable | answered-without-dispatch | dispatch-unknown | answered-directly | no-file-access | host-error | empty-answer.
# reachable needs the nonce in the answer AND an observed subagent dispatch (evidence line `dispatch-observed: yes|no|unknown`),
# read from the host's own structured output that the adapter copies to <record-file>.events (see dispatch_observed below).
# A token in the answer alone proves nothing (the model can read the agent file itself): answered-without-dispatch exits 1;
# an output that cannot show a dispatch (unknown) is never reachable.
# NOT proven (the evidence says so: host-loaded): that the host loaded the agent.
# No override exists for the installer or the adapters: install.sh and benchmarks/eval/hosts/<h>.sh are found ONLY
# relative to this file. Env vars read, and why each is safe:
#   SMOKE_LIVE  compared to the exact string 1, never executed or expanded into a command
#   HOME, USER  only fed to the redaction filter as literal strings (HOME is then reset for the children)
#   TMPDIR      only the parent of mktemp -d; removed on exit
#   PATH        the shell's own lookup of `claude`/`codex --version` (the owner's own PATH)
#   EVAL_NO_SANDBOX, EVAL_CLAUDE_NO_SANDBOX  UNSET here so the adapter always sandboxes
# The adapters read further EVAL_* variables themselves (auth, see benchmarks/eval/lib/auth.sh). Evidence is redacted.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
host="" out="" extra=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --host) [[ $# -ge 2 ]] || { echo "usage: SMOKE_LIVE=1 host-live-smoke.sh --host claude|codex --out FILE" >&2; exit 2; }; host="$2"; shift 2 ;;
    --out)  [[ $# -ge 2 ]] || { echo "usage: --out needs a path" >&2; exit 2; }; out="$2"; shift 2 ;;
    *) extra=1; shift ;;
  esac
done
if [[ $extra -eq 1 || -z "$out" ]]; then echo "usage: SMOKE_LIVE=1 host-live-smoke.sh --host claude|codex --out FILE" >&2; exit 2; fi
case "$host" in claude|codex) ;; *) echo "host-live-smoke: unknown host '$host' (want claude or codex)" >&2; exit 2 ;; esac
if [[ "${SMOKE_LIVE:-}" != 1 ]]; then
  echo "host-live-smoke: refusing to run: set SMOKE_LIVE=1 (this makes a paid, real $host call)" >&2; exit 3
fi
# the smoke always runs sandboxed: drop every opt-out the adapters read
unset EVAL_NO_SANDBOX EVAL_CLAUDE_NO_SANDBOX
hosts_dir="$here/benchmarks/eval/hosts"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/host-live-smoke.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
home="$tmp/home"; mkdir -p "$home" "$tmp/work"
case "$host" in claude) cfg="$home/.claude" ;; codex) cfg="$home/.codex" ;; esac
nonce="SMK$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
printf '%s\n' "SMOKE_TOKEN=$nonce" > "$tmp/work/fixture.txt"
printf '%s\n' "Use the prod-scout agent. Follow its instructions. Checklist: report the value of SMOKE_TOKEN in the fixture file, as 'SMOKE_TOKEN=<value> (fixture.txt:<line>)'. If absent: NOT FOUND." > "$tmp/prompt.txt"
# literal (no regex) HOME, USER only as a whole word/path component, emails -> <email>
scrub() { python3 -I -c 'import sys,re
home,user=sys.argv[1:3]; t=sys.stdin.read()
t=re.sub(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}","<email>",t)
if home and home!="/": t=t.replace(home,"<HOME>")
t=re.sub(r"/(Users|home)/[^/\s]+","<HOME>",t)
if user: t=re.sub(r"(?<![A-Za-z0-9._-])"+re.escape(user)+r"(?![A-Za-z0-9._-])","<USER>",t)
sys.stdout.write(t)' "$HOME" "${USER:-}"; }
# install into the TEMPORARY home only
if ! HOME="$home" CLAUDE_CONFIG_DIR="$home/.claude" CODEX_HOME="$home/.codex" bash "$here/install.sh" --host "$host" >"$tmp/install.log" 2>&1; then
  echo "host-live-smoke: install into the temporary home failed" >&2; tail -n 5 "$tmp/install.log" | scrub >&2; exit 1
fi
n2="AG$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
agent="$cfg/agents/prod-scout.md"; [[ $host == codex ]] && agent="$cfg/agents/prod-scout.toml"
chmod u+w "$agent" 2>/dev/null
python3 -I - "$agent" "$host" "$n2" <<'PY' || { echo "host-live-smoke: cannot append the nonce to the installed agent" >&2; exit 1; }
import sys
p, host, n = sys.argv[1:4]
s = open(p, encoding="utf-8").read()
ins = "End your answer with the line AGENT-NONCE:" + n
if host == "codex":
    out = []
    for ln in s.split("\n"):
        if ln.startswith("developer_instructions = ") and ln.endswith('"'):
            ln = ln[:-1] + "\\n\\n" + ins + '"'
        out.append(ln)
    s = "\n".join(out)
else:
    s = s.rstrip("\n") + "\n\n" + ins + "\n"
open(p, "w", encoding="utf-8").write(s)
PY
grep -Fq "AGENT-NONCE:$n2" "$agent" || { echo "host-live-smoke: nonce not in the installed agent" >&2; exit 1; }
if grep -Fq "$n2" "$tmp/prompt.txt"; then echo "host-live-smoke: internal error: nonce leaked into the prompt" >&2; exit 1; fi
version="$(HOME="$home" CLAUDE_CONFIG_DIR="$home/.claude" CODEX_HOME="$home/.codex" "$host" --version 2>&1 | head -n 1 | cut -c1-80)"; version="${version:-unknown}"
ans="$tmp/answer.txt"; usage="$tmp/usage.json"
# dispatch_observed <host> <events-file> -> yes | no | unknown (stdout). The adapter copies the host's raw structured output to <record>.events.
# ASSUMPTIONS (the real shapes are NOT known from this repo; they need the owner's live run to confirm):
#  claude: in smoke mode the adapter runs `--output-format stream-json --verbose` (JSON Lines, last line type=result) and copies the
#          whole stream. Shape taken from the CLI's documented stream format, NOT verified against a live run: assistant events
#          {"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent"|"Task","input":{...prod-scout...}}]}}.
#          tool_use named Agent/Task with input.subagent_type == "prod-scout" EXACTLY -> yes (a Task to another agent whose prompt merely
#          mentions the name does not count); assistant events without one -> no; no assistant event -> unknown.
#  codex:  an `item.*` event whose item.type contains "collab" or whose item.tool is "spawn_agent" (a child thread was spawned). ASSUMED name
#          field: `agent_type` (or `agent_name`) anywhere in that item. Names prod-scout -> yes; names only other agents -> no; a spawn item
#          that carries no such field -> unknown (never yes). Item events without a spawn -> no. No item.* events at all -> unknown.
dispatch_observed() { python3 -I - "$@" <<'PY'
import sys, json, re
host, p = sys.argv[1:3]
try:
    raw = open(p, encoding="utf-8", errors="replace").read()
except OSError:
    print("unknown"); sys.exit()
docs = []
try:
    docs = [json.loads(raw)]
except ValueError:
    for ln in raw.splitlines():
        try:
            docs.append(json.loads(ln))
        except ValueError:
            pass
def walk(x):
    if isinstance(x, dict):
        yield x
        for v in x.values():
            yield from walk(v)
    elif isinstance(x, list):
        for v in x:
            yield from walk(v)
nodes = [n for d in docs for n in walk(d)]
s = lambda v: v if isinstance(v, str) else ""
if len(sys.argv) > 3:   # evidence of WHAT was observed, KEY NAMES and types only, never values (so the real spawn shape can be read off a live run)
    ok = lambda v: re.sub(r"[^A-Za-z0-9_.-]", "?", s(v))[:40]
    ks = lambda d: "{" + ",".join(sorted({ok(k) for x in walk(d) for k in x})) + "}"
    if host == "claude":
        out = " ".join("tool_use=%s%s" % (ok(n.get("name")), ks(n.get("input"))) for n in nodes if n.get("type") == "tool_use")[:300] or "tool_use=none"
    else:
        its = [n["item"] for n in nodes if s(n.get("type")).startswith("item.") and isinstance(n.get("item"), dict)]
        sp = [i for i in its if "collab" in s(i.get("type")) or i.get("tool") == "spawn_agent"]
        out = ("item-types=" + (",".join(sorted({ok(i.get("type")) for i in its})) or "none") + " spawn=" + (" ".join(ok(i.get("type")) + ks(i) for i in sp) or "none"))[:300]
    print(out); sys.exit()
if host == "claude":
    seen = any(n.get("type") == "assistant" for n in nodes)
    hit = any(n.get("type") == "tool_use" and n.get("name") in ("Agent", "Task") and isinstance(n.get("input"), dict) and n["input"].get("subagent_type") == "prod-scout" for n in nodes)
    print("yes" if hit else ("no" if seen else "unknown"))
else:
    its = [n["item"] for n in nodes if s(n.get("type")).startswith("item.") and isinstance(n.get("item"), dict)]
    col = [i for i in its if "collab" in s(i.get("type")) or i.get("tool") == "spawn_agent"]
    nm = lambda i: [x.get(k) for x in walk(i) for k in ("agent_type", "agent_name") if isinstance(x.get(k), str)]
    if any("prod-scout" in nm(i) for i in col): print("yes")
    elif any(nm(i) for i in col): print("no")
    elif col: print("unknown")
    else: print("no" if its else "unknown")
PY
}
"$hosts_dir/$host.sh" "$tmp/work" "$cfg" "$tmp/prompt.txt" "$ans" "$usage" "" 1 read-only "" --smoke-dispatch "$home/tools.txt" >"$tmp/host.out" 2>"$tmp/host.err"
rc=$?
loaded=no
if [[ -s "$ans" ]] && grep -Fq "AGENT-NONCE:$n2" "$ans"; then loaded=yes; fi
ditems="$(dispatch_observed "$host" "$home/tools.txt.events" items 2>/dev/null | tr -d '\n' | cut -c1-300)"; ditems="${ditems:-none}"
dispatch="$(dispatch_observed "$host" "$home/tools.txt.events" 2>/dev/null)"; [[ "$dispatch" == yes || "$dispatch" == no ]] || dispatch=unknown
reach=no; [[ $loaded == yes && $dispatch == yes ]] && reach=yes
has_token=no; [[ -s "$ans" ]] && grep -Fq "$nonce" "$ans" && has_token=yes   # the fixture's SMOKE_TOKEN value: proves file access
names_scout=no; [[ -s "$ans" ]] && grep -Fq "prod-scout" "$ans" && names_scout=yes
if [[ $rc -ne 0 ]]; then diag="host-error"
elif [[ ! -s "$ans" ]]; then diag="empty-answer"
elif [[ $loaded == yes ]]; then
  case "$dispatch" in yes) diag="reachable" ;; no) diag="answered-without-dispatch" ;; *) diag="dispatch-unknown" ;; esac
elif [[ $has_token == yes ]]; then diag="answered-directly"
else diag="no-file-access"; fi
tools="$(head -n 1 "$home/tools.txt" 2>/dev/null | scrub | tr -d '\n' | cut -c1-300)"; tools="${tools:-unknown}"
# first 40 answer lines: scrubbed, n2 removed (it must never appear in the evidence), each line prefixed so it cannot forge a key
ahead="$(head -n 40 "$ans" 2>/dev/null | scrub | sed -e "s/$n2/<NONCE>/g" -e 's/^/  | /')"
case "$rc" in 0) errc=none ;; 78) errc=auth ;; 79) errc=sandbox ;; *) errc=host ;; esac
etail="$(tail -n 3 "$tmp/host.err" 2>/dev/null | scrub | tr '\n' ' ' | cut -c1-300)"
redact() {
  sed -E -e 's/(sk-|ghp_|gho_|xox[bap]-|AKIA)[A-Za-z0-9_-]{8,}/[REDACTED]/g' \
         -e 's/([Bb]earer )[A-Za-z0-9._~+\/=-]{8,}/\1[REDACTED]/g' \
         -e 's/((token|key|secret|password)[A-Za-z_]*[=:] *)[^ ]{8,}/\1[REDACTED]/gI'
}
{
  echo "host: $host"
  echo "version: $version"
  echo "exit: $rc"
  echo "error: $errc"
  echo "agent-reachable: $reach"
  echo "diagnosis: $diag"
  echo "agent-file: ${agent#"$home"/}"
  echo "answer-names-prod-scout: $names_scout"
  echo "answer-has-smoke-token: $has_token"
  echo "tools-allowed: $tools"
  echo "dispatch-observed: $dispatch"
  echo "dispatch-items: $ditems"
  echo "host-loaded: not proven (installed where the host looks; a model with file tools could read it)"
  echo "stderr-tail: $etail"
  echo "timestamp: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "answer-head (first 40 lines):"
  printf '%s\n' "$ahead"
} | redact | sed -e "s/$n2/<NONCE>/g" > "$out"
[[ $rc -eq 0 && $reach == yes ]] && exit 0
exit 1
