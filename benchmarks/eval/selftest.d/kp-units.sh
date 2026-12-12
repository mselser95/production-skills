#!/usr/bin/env bash
: "${here?}" "${tmp?}" "${GUARD?}"  # the contract: shared variables the entry (selftest.sh) assigns before sourcing this part
# selftest.d/kp-units.sh -- the keepcell mutation + property cases (7ap-7as, 7ay, 7bz, 7ca-7cf, the kppmut and kpmut lists) moved out of 02/03 VERBATIM, each behind slice_mine.
# Sourced by ../selftest.sh in EVERY part (never inside `if owned g1`): the kp cases are sliced across the kp parts (SLICES below).
if slice_mine kpmut-ap; then
kpmut ap lib/keepcell.py 's|^SECRET_NAME = .*|SECRET_NAME = re.compile(r"(?i)KEY\|TOKEN")|' env-name kpdirect
fi
if slice_mine kpmut-aq; then
kpmut aq lib/keepcell.py 's| and _env_secret(v)}| and len(v) >= 4}|' env-value kpdirect
fi
if slice_mine kpmut-ar; then
kpmut ar lib/keepcell.py 's|os.O_EXCL|os.O_TRUNC|' overwrite kpdirect
fi
if slice_mine kpmut-as; then
kpmut as lib/keepcell.py 's|    if not text.strip():|    if False:|' noanswer kpdirect
fi
if slice_mine 7ay; then
kp="$(kpprop "$here/lib")"; note "7ay property: base64 40/44=, url-safe 40, hex 40, HEX 40, [a-z0-9] 40, base32 32 and APIKEY/PASSWD/SESSIONID/API_KEY(7)/DB_PASSWORD(6) values are redacted at >= 99 % of 200; 200 paths, 50 identifiers and common literals survive 100 %" "$([[ -z "$kp" ]] && cellsall "$tmp/kpprop.rates" && echo 0 || echo 1)" "bad: $kp rates: $(tr '\n' ';' <"$tmp/kpprop.rates")"
fi
if slice_mine 7bz; then
kp="$(kpprop "$here/lib" "survive-ident,hex40-2piece" 200)"; kn="$(kpprop "$here/lib" "no-such-cell" 200)"
note "7bz property cell filter: the unmutated lib passes the two chosen cells (nothing failing), and a filter naming no cell reports NO-CELL-RAN (a mutant that ran nothing cannot pass)" "$([[ -z "$kp" && "$kn" == *NO-CELL-RAN:no-such-cell* ]] && echo 0 || echo 1)" "got: [$kp] [$kn]"
fi
if slice_mine 7ca; then
kp="$(kpempty "$tmp/kpprop.py")"; note "7ca the property runner given EMPTY filter arguments runs every cell it defines (cells executed N of N pinned, N > 0, nothing failing)" "$([[ -z "$kp" ]] && echo 0 || echo 1)" "$kp"
fi
if slice_mine 7cb; then
sed 's/ or None   # an EMPTY filter/   # an EMPTY filter/' "$tmp/kpprop.py" >"$tmp/kpprop-m1.py"
if cmp -s "$tmp/kpprop.py" "$tmp/kpprop-m1.py"; then note "7cb mutation applied" 1 "sed changed nothing"; else kp="$(kpempty "$tmp/kpprop-m1.py")"; note "7cb mutant (the empty-filter fix reverted) is RED on 7ca" "$([[ -n "$kp" ]] && echo 0 || echo 1)" "still green"; fi
fi
if slice_mine 7cc; then
sed 's/^ONLY = .*$/ONLY = []/' "$tmp/kpprop.py" >"$tmp/kpprop-m2.py"
if cmp -s "$tmp/kpprop.py" "$tmp/kpprop-m2.py"; then note "7cc mutation applied" 1 "sed changed nothing"; else kp="$(KPPY="$tmp/kpprop-m2.py" kpprop "$here/lib")"; note "7cc mutant (a filter leaks into the real run: zero cells run) is RED on the real 7ay call (CELLS-EXECUTED)" "$([[ "$kp" == *CELLS-EXECUTED-0-OF* ]] && echo 0 || echo 1)" "got: [$kp]"; fi
fi
if slice_mine 7cd; then
# 7cd: on() skipping ONE cell silently (before it even records the label) shrinks `ran` and `seen` together, which the old "N of N defined" could not see; the pinned list can.
sed 's/^def on(label):$/def on(label):\n    if label == "pem": return False/' "$tmp/kpprop.py" >"$tmp/kpprop-m3.py"
if cmp -s "$tmp/kpprop.py" "$tmp/kpprop-m3.py"; then note "7cd mutation applied" 1 "sed changed nothing"; else kp="$(KPPY="$tmp/kpprop-m3.py" kpprop "$here/lib")"; note "7cd mutant (on() silently skips the cell 'pem') is RED on the real 7ay call (CELLS-EXECUTED + UNEXECUTED:pem)" "$([[ "$kp" == *CELLS-EXECUTED-70-OF-71* && "$kp" == *UNEXECUTED:pem* ]] && echo 0 || echo 1)" "got: [$kp]"; fi
fi
if slice_mine 7ce; then
# 7ce: ONE cell executing twice (71 labels run, 70 distinct): a SET comparison stayed green; the multiset is red and names it.
sed 's/^def on(label):$/def on(label):\n    if label == "pem": ran.append(label)/' "$tmp/kpprop.py" >"$tmp/kpprop-m4.py"
if cmp -s "$tmp/kpprop.py" "$tmp/kpprop-m4.py"; then note "7ce mutation applied" 1 "sed changed nothing"; else kp="$(KPPY="$tmp/kpprop-m4.py" kpprop "$here/lib")"; note "7ce mutant (the cell 'pem' executes twice) is RED on the real 7ay call (CELLS-EXECUTED-70-OF-71 + DUPLICATE:pem)" "$([[ "$kp" == *CELLS-EXECUTED-70-OF-71* && "$kp" == *DUPLICATE:pem* ]] && echo 0 || echo 1)" "got: [$kp]"; fi
fi
if slice_mine 7cf; then
# 7cf: a RENAMED cell (the pinned label no longer executes, a new one does) prints "executed 70 of 71", never "71 of 71" next to a failure.
sed 's/^def on(label):$/def on(label):\n    if label == "pem": label = "pem-renamed"/' "$tmp/kpprop.py" >"$tmp/kpprop-m5.py"
if cmp -s "$tmp/kpprop.py" "$tmp/kpprop-m5.py"; then note "7cf mutation applied" 1 "sed changed nothing"; else : >"$tmp/kpm5.rates"; kp="$("$GUARD" python3 -I -B "$tmp/kpprop-m5.py" "$here/lib" "$tmp/kpm5.rates" 2>&1)"; note "7cf mutant (the cell 'pem' renamed) is RED and the count line says 70 of 71, not 71 of 71" "$([[ "$kp" == *UNEXECUTED:pem* && "$kp" == *UNPINNED:pem-renamed* ]] && grep -qx 'cells executed 70 of 71 pinned' "$tmp/kpm5.rates" && echo 0 || echo 1)" "got: [$kp] $(tail -n 1 "$tmp/kpm5.rates")"; fi
fi
if slice_mine kppmut-ba; then
kppmut ba 's|_entropy(v) >= 3.0|_entropy(v) >= 6.5|' b32-32
fi
if slice_mine kppmut-bb; then
kppmut bb 's|    return sum(p in BIGRAMS|    return False and sum(p in BIGRAMS|' survive-path
fi
if slice_mine kppmut-bc; then
kppmut bc 's|SECRET_SUBSTR.search(k) and not|False and not|' env-APIKEY
fi
if slice_mine kppmut-bd; then
kppmut bd 's|\[0-9a-fA-F-\]+|[0-9a-fA-F]+|; s|all(c in "abcdef" for c in letters)|False|; s|    if sum(c.isdigit() for c in run) > 0.15 \* len(run):|    if False:|' uuid
fi
if slice_mine kppmut-bg; then
kppmut bg 's|ENV_MIN_SUBSTR and _plain(v)|ENV_MIN_SUBSTR and _plain(v) and _looks_random(v)|' env-PGPASSWORD-12lc
fi
if slice_mine kppmut-bh; then
kppmut bh 's|    if _glued_path(run, m.string, m.end()):|    if (m.start() > 0 and m.string[m.start() - 1] == ".") or _glued_path(run, m.string, m.end()):|' dot-preceded
fi
if slice_mine kppmut-bi; then
kppmut bi 's|\[a-z\]{1,5}(?!\[A-Za-z0-9\])|[A-Za-z0-9]|' numpath-.J7q9
fi
if slice_mine kppmut-bk; then
kppmut bk 's|or _segments_ok(run))|or run.count("/") >= 4)|' slash64-json
fi
if slice_mine kppmut-bl; then
kppmut bl 's|VARREF.fullmatch(val) or _cmdsubst(val)|val.startswith("$")|' dollar-15
fi
if slice_mine kppmut-bm; then
kppmut bm 's|^JOIN_MIN = 24|JOIN_MIN = 200|' chunk3-b32
fi
if slice_mine kppmut-bq; then
kppmut bq 's|if (cw + dw) \* 5 < 4 \* (len(core) + dw):|if False:|' survive-realistic
fi
if slice_mine kppmut-bs; then
kppmut bs 's|if (cw + dw) \* 5 < 4 \* (len(core) + dw):|if not all(len(seg) == len(core[0]) for seg in core[:-1]):|' chunk3-ragged
fi
if slice_mine kppmut-bt; then
kppmut bt 's|if seg.lower() in DIRWORDS:|if False:|' survive-realistic
fi
if slice_mine kppmut-bu; then
kppmut bu 's|(_wordy(run) and not _chunked(run))|_wordy(run)|' chunk3-ragged-b32 200 20000 0.993
fi
if slice_mine kppmut-bv; then
kppmut bv 's|if seg.lower() in DIRWORDS:|if re.fullmatch(r"[a-z]{4,}", seg):|' lb32-4piece 2000
fi
if slice_mine kppmut-bx; then
kppmut bx 's|if i + 2 < len(parts) and all(|if False and all(|' dates-survive
fi
if slice_mine kppmut-by; then
kppmut by 's#^DATE_PIECES = \[.*\]$#DATE_PIECES = [r"[a-z][0-9]{2}"] * 3#' letter2digit-x12
fi
if slice_mine kppmut-bw; then
kppmut bw 's#|x\[0-9\]{2}", seg)#|x[0-9]{2}|[a-z][0-9]{1,2}", seg)#' hex40-2piece
fi
if slice_mine kppmut-br; then
kppmut br 's|return sum(_dirlike(seg) for seg in core) \* 2 < len(core) and _looks_random(joined)|return _looks_random(joined)|' survive-realistic
fi
if slice_mine kppmut-bo; then
kppmut bo 's|< len(core) and _looks_random(joined)|< len(core)|' survive-single-letter
fi
if slice_mine kppmut-bp; then
kppmut bp 's|any(_arg_random(tok) for tok in|any(False for tok in|' cmdsub-echo-20
fi
if slice_mine kppmut-bn; then
kppmut bn 's|or _cmdsubst(val) or|or val.startswith("$(") or|' cmdsub-15
fi
if slice_mine kppmut-bj; then
kppmut bj 's|    text = NAMEVAL.sub(_nameval, text)|    pass|' text-rule
fi
if slice_mine kppmut-be; then
kppmut be 's|^ENV_MIN = 6|ENV_MIN = 8|' env-API_KEY-7
fi
if slice_mine kpmut-an; then
kpmut an lib/keepcell.py 's|    if _glued_path(run, m.string, m.end()):|    if False:|; s|    return sum(p in BIGRAMS|    return False and sum(p in BIGRAMS|' path kpdirect
fi
if slice_mine kpmut-ax; then
kpmut ax lib/keepcell.py 's|(?<!\[A-Za-z0-9._%+-\])||; s|{1,64}@|+@|' slow kpdirect
fi
if slice_mine kpmut-ay; then
kpmut ay lib/keepcell.py 's|{0,31}://|*://|' slow kpdirect
fi
if slice_mine kpmut-az; then
kpmut az lib/keepcell.py 's|(?<!\[A-Za-z0-9_-\])eyJ|eyJ|; s|{8,4096}|{8,}|g' slow kpdirect
fi
if slice_mine kpmut-at; then
kpmut at run.sh 's|"".join("%%%02X" % b for b in m.group(0).encode())|"_"|' collide kpnames
fi
if slice_mine kpmut-au; then
kpmut au run.sh 's|cells_base="\$out.run"|cells_base="$out"|' outtxt kpnames
fi
if slice_mine kpmut-av; then
kpmut av run.sh 's|no_answer="timeout"|no_answer="unknown"|' timeout kpnames
fi
kp_close
for kp_g in $(seq 0 $((KP_N - 1))); do own "gkp$kp_g" || true; done   # the guards' consultation, once per group (17p)
