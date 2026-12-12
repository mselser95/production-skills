#!/usr/bin/env bash
: "${tmp?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
: "${here?}"  # the eval dir (selftest.sh) -- the 7kc cases below read $here/lib
# selftest.d/02-lib-keepcell.sh -- helpers and cases of section 7 (keepcell mutations, property checks); inside `if owned g1` of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
# 7kc-7kf: kept evidence is complete (a 200 KB answer and a stream with a middle section are stored whole in <dest>.gz, a hit of the hard cap is
# written down) and a shell/compose interpolation is never mistaken for a secret. Secret-shaped inputs are built at run time from pieces.
kpev() { # kpev <lib dir> <work dir> -> failing ids (whole, stream, cap, interp, literal, newline)
  local w="$2" bad="" lib="$1" pw
  rm -rf "$w"; mkdir -p "$w"; pw="Hunt""er2xyzQ"
  python3 -I -B -c 'import sys
sys.stdout.write("".join("line %05d keep this ordinary text\n" % i for i in range(6000)))' >"$w/big.txt"   # ~200 KB, nothing secret-shaped
  python3 -I -B "$lib/keepcell.py" "$w/big.txt" "$w/o/big.txt" 65536 2>/dev/null
  { [[ "$(wc -c <"$w/o/big.txt")" -le 65536 ]] && python3 -I -B -c 'import gzip,sys; sys.exit(0 if gzip.open(sys.argv[1]).read()==open(sys.argv[2],"rb").read() else 1)' "$w/o/big.txt.gz" "$w/big.txt"; } || bad="$bad whole"
  { printf 'head1\nhead2\n'; python3 -I -B -c 'print("pad line of the stream\n"*9000)'; printf 'MIDDLE-DECISION-MARK parser chose X\n'; python3 -I -B -c 'print("pad line of the stream\n"*9000)'; printf 'tail\n'; } >"$w/s.txt"
  python3 -I -B "$lib/keepcell.py" "$w/s.txt" "$w/o/s.stream.txt" 65536 2>/dev/null
  { ! grep -q MIDDLE-DECISION-MARK "$w/o/s.stream.txt" && python3 -I -B -c 'import gzip,sys; sys.exit(0 if gzip.open(sys.argv[1]).read()==open(sys.argv[2],"rb").read() else 1)' "$w/o/s.stream.txt.gz" "$w/s.txt"; } || bad="$bad stream"
  KEEPCELL_FULL_CAP=100000 python3 -I -B "$lib/keepcell.py" "$w/big.txt" "$w/o/capped.txt" 65536 2>"$w/cap.err"
  { python3 -I -B -c 'import gzip,sys; d=gzip.open(sys.argv[1]).read(); sys.exit(0 if len(d)<=100000 and d.rstrip().endswith(b"[truncated at 100000 bytes]") else 1)' "$w/o/capped.txt.gz" && grep -q 'hard cap' "$w/cap.err"; } || bad="$bad cap"
  printf 'services:\n  db:\n    environment:\n      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?set it}\n      API_TOKEN: ${API_TOKEN}\n' >"$w/i.txt"
  python3 -I -B "$lib/keepcell.py" "$w/i.txt" "$w/o/i.txt"
  { grep -qF 'POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?[REDACTED]}' "$w/o/i.txt" && grep -qF 'API_TOKEN: ${API_TOKEN}' "$w/o/i.txt" && ! grep -qF 'set it' "$w/o/i.txt"; } || bad="$bad interp"
  printf 'A: ${X:?%s}\nB: ${X?%s}\nC: ${X:?abc%s\nD: ${X:-%s}\nPOSTGRES_PASSWORD: %s\nDB_PASSWORD=${DB_PASSWORD:-%s}\nE_PASSWORD: ${X}%s\nF: ${PW:-hunter2}\nG: ${PW:-abc def}\nH: ${A:-${B}%s}\n' \
    "$pw" "$pw" "$pw" "$pw$pw$pw" "$pw" "$pw" "tail-$pw" "$pw" >"$w/l.txt"
  python3 -I -B -c 'import sys; sys.stdout.write("U: ${X:?" + "a1B2" * 75 + "\nnext: ok\n")' >>"$w/l.txt"
  python3 -I -B "$lib/keepcell.py" "$w/l.txt" "$w/o/l.txt"
  { ! grep -qF "$pw" "$w/o/l.txt" && ! grep -q 'hunter2\|abc def\|a1B2' "$w/o/l.txt" && grep -qF 'A: ${X:?[REDACTED]}' "$w/o/l.txt" && grep -qF 'B: ${X?[REDACTED]}' "$w/o/l.txt" \
    && grep -qF 'F: ${PW:-[REDACTED]}' "$w/o/l.txt" && grep -qF 'U: ${X:?[REDACTED]}' "$w/o/l.txt" && grep -qF 'next: ok' "$w/o/l.txt"; } || bad="$bad literal"
  printf 'a_key: %s\nnext: x\r\nz: y\n' "$pw" >"$w/n.txt"
  python3 -I -B -c 'import json,sys; sys.stdout.write(json.dumps({"t": open(sys.argv[1], newline="").read()}) + "\n")' "$w/n.txt" >"$w/n.json"
  python3 -I -B "$lib/keepcell.py" "$w/n.txt" "$w/o/n.txt"; python3 -I -B "$lib/keepcell.py" "$w/n.json" "$w/o/n.json"
  { [[ "$(od -c <"$w/o/n.txt" | tr -d ' \n')" == "$(printf 'a_key: [REDACTED]\nnext: x\r\nz: y\n' | od -c | tr -d ' \n')" ]] \
    && grep -qF 'a_key: [REDACTED]\nnext: x\r\nz: y' "$w/o/n.json" && ! grep -qF "$pw" "$w/o/n.json"; } || bad="$bad newline"
  printf 'a_key: Hunt\\\\ner2xyzQ\nb_key: Hunt\\\\\\\\ner3xyzQ\n' >"$w/e.txt"   # a secret with an escaped backslash then n, raw (2 and 4 backslashes): value, never a terminator
  python3 -I -B -c 'import json,sys; sys.stdout.write(json.dumps({"t": "a_key: Hunt" + chr(92) + "ner2xyzQ\nnext: x"}) + "\n")' >"$w/e.json"   # JSON of a value holding ONE real backslash: `\\n` on the wire
  python3 -I -B "$lib/keepcell.py" "$w/e.txt" "$w/o/e.txt"; python3 -I -B "$lib/keepcell.py" "$w/e.json" "$w/o/e.json"
  { ! grep -q 'er2xyzQ\|er3xyzQ' "$w/o/e.txt" "$w/o/e.json" && grep -qF 'a_key: [REDACTED]' "$w/o/e.txt" && grep -qF 'b_key: [REDACTED]' "$w/o/e.txt" \
    && grep -qF 'a_key: [REDACTED]\nnext: x' "$w/o/e.json"; } || bad="$bad newline"
  echo "${bad# }"
}
kp="$(kpev "$here/lib" "$tmp/kpev-ctl" 2>&1)"; note "7kc keepcell.py: a 200 KB answer and a stream with a middle section are kept whole (gunzip byte-identical), the 8 MiB hard cap writes a marker and a stderr line, \${VAR:?msg} / \${VAR} survive, a literal password (also as a \${VAR:-default}) is still redacted" "$([[ -z "$kp" ]] && echo 0 || echo 1)" "failing: $kp"
kpevmut() { # kpevmut <id> <sed> <want id>
  local m="$tmp/kpev-mut-$1" out
  rm -rf "$m"; mkdir -p "$m/lib"; cp -R "$here/lib/." "$m/lib/"
  sed -i.bak "$2" "$m/lib/keepcell.py"; rm -f "$m/lib/keepcell.py.bak"
  if cmp -s "$here/lib/keepcell.py" "$m/lib/keepcell.py"; then note "7$1 mutation applied" 1 "sed changed nothing"; return; fi
  out="$(kpev "$m/lib" "$m/w" 2>&1)"; if [[ "$out" == *"$3"* ]]; then r=0; else r=1; fi; note "7$1 mutant RED on '$3'" "$r" "got: $out"
}
kpevmut kd 's|        if full is not None:|        if False:|' whole
kpevmut ke 's|        out.append("\[REDACTED\]}")|        out.append(text[m.end():j] + "}")|' literal
kpevmut kg 's|        while j < n and text\[j\] != "\\n":|        while False:|' literal
kpevmut kh 's|    text = _interp_scrub(text)||' literal
kpevmut ki 's|VARREF.fullmatch(val) or _cmdsubst|_cmdsubst|' interp
kpevmut kj 's| or REDREF.fullmatch(val)||' interp
kpevmut kn 's|(?<!\\\\)(?:\\\\\\\\)\*||g' newline
kpevmut kf 's|if len(full) > fcap:|if False:|' cap
