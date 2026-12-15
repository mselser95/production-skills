#!/usr/bin/env bash
: "${here?}" "${skills?}" "${tmp?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
# selftest.d/01-lib-lint.sh -- helpers and cases of sections 7 (lint, keepcell checks); inside `if owned g1` of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
# every deliberately failing lint case below keeps evidence: into scratch, never into the repo's default .eval-lint-failures (case 7ev5 asserts it)
export EVAL_LINT_KEEP="$tmp/lint-keep-default"
repo_keep="$here/../../.eval-lint-failures"; keep_before="$(ls -A "$repo_keep" 2>/dev/null | sort | tr '\n' ' ')"
mktask "$tmp/l-good" prod-review t-good heldout good >/dev/null
lint_case "7a lint GREEN on a good task" "$tmp/l-good" 0 "lint: ok"
mktask "$tmp/l-vac" prod-review t-vac heldout always0 >/dev/null
lint_case "7b lint RED on a vacuous grader (always exit 0)" "$tmp/l-vac" 1 "UNSOLVED fixture"
mktask "$tmp/l-never" prod-review t-never heldout always1 >/dev/null
lint_case "7c lint RED on a grader that always exits 1" "$tmp/l-never" 1 "REFERENCE solution"
mktask "$tmp/l-leak" prod-review t-leak heldout good "Please run prod-review on this repo." >/dev/null
lint_case "7d lint RED on a prompt naming the skill" "$tmp/l-leak" 1 "prompt names the skill"
mktask "$tmp/l-nohold" prod-review t-dev dev good >/dev/null
lint_case "7e lint RED on a skill with no heldout task" "$tmp/l-nohold" 1 "no heldout task"
mkdir -p "$tmp/l-empty"
lint_case "7f lint exit 2 on an empty corpus, 0 with --allow-empty" "$tmp/l-empty" 2 "nothing checked"
out="$(bash "$here/lint.sh" --allow-empty "$tmp/l-empty" 2>&1)"; rc7=$?; if [[ $rc7 -eq 0 && "$out" == *"checked nothing"* ]]; then r=0; else r=1; fi; note "7g --allow-empty says it checked nothing" "$r" "$out"
# 7h-7n: the plan/diff rule (lib/plandiff.py via lint.sh). mkplan <root> <id> <plan "files:" body> <setup body>: a good task whose fixture has
# old.txt and a change plan, and whose fixture.setup.sh applies <setup body> as the uncommitted change.
mkplan() {
  local d; d="$(mktask "$1" prod-review "$2" heldout good)"
  mkdir -p "$d/fixture/.prod/context"; echo old >"$d/fixture/old.txt"; echo keep >"$d/fixture/keep.txt"
  printf 'context: x\nsemantic_events: []\nfiles:\n%s\nnew_states: []\n' "$3" >"$d/fixture/.prod/context/change-plan.yaml"
  printf '#!/usr/bin/env bash\nset -eu\n%s\n' "$4" >"$d/fixture.setup.sh"
}
PL_NEW=$'  - path: new.txt\n    action: create'
PL_MOD=$'  - path: old.txt\n    action: modify'
PL_DEL=$'  - path: old.txt\n    action: delete'
mkplan "$tmp/p-ok" p-ok "$PL_NEW"$'\n'"  - path: old.txt"$'\n'"    action: modify" "echo n >new.txt; echo m >>old.txt"
lint_case "7h plan/diff GREEN: create + modify match the diff" "$tmp/p-ok" 0 "plan matches diff"
mkplan "$tmp/p-cx" p-cx $'  - path: old.txt\n    action: create' "echo m >>old.txt"
lint_case "7i plan/diff RED: create of a file that already exists" "$tmp/p-cx" 1 "plan says create but the file already exists"
mkplan "$tmp/p-cn" p-cn "$PL_NEW"$'\n'"$PL_MOD" "echo m >>old.txt"
lint_case "7j plan/diff RED: create the diff never adds" "$tmp/p-cn" 1 "plan says create but the diff does not add it"
mkplan "$tmp/p-mu" p-mu "$PL_MOD"$'\n  - path: keep.txt\n    action: modify' "echo m >>keep.txt"
lint_case "7k plan/diff RED: modify of a file the diff leaves alone" "$tmp/p-mu" 1 "plan says modify but the diff does not change it"
mkplan "$tmp/p-dk" p-dk "$PL_DEL"$'\n  - path: keep.txt\n    action: modify' "echo m >>keep.txt"
lint_case "7l plan/diff RED: delete of a file that is still there" "$tmp/p-dk" 1 "plan says delete but the file is still there"
mkplan "$tmp/p-un" p-un "$PL_MOD" "echo m >>old.txt; echo z >extra.txt"
lint_case "7m plan/diff RED: a change outside the plan" "$tmp/p-un" 1 "extra.txt: the diff changes it but the plan does not list it"
mkplan "$tmp/p-dok" p-dok "$PL_DEL" "rm old.txt"
lint_case "7n plan/diff GREEN: delete that deletes" "$tmp/p-dok" 0 "plan matches diff"
# 7o-7q: a failed RED/GREEN check keeps its evidence (the flake whose grader output died with lint's tmpdir): the FAIL line names an existing
# dir holding the grader outputs, a passing run keeps nothing, and a lint.sh without the keep step is caught.
mktask "$tmp/l-ev" prod-review t-ev heldout always1 >/dev/null
evk="$tmp/ev-keep"; rm -rf "$evk"
evout="$(EVAL_LINT_KEEP="$evk" bash "$here/lint.sh" "$tmp/l-ev" 2>&1)"
evdir="$(printf '%s\n' "$evout" | sed -n 's/.*REFERENCE solution.*\[evidence: \(.*\)\]$/\1/p' | head -n 1)"
if [[ -n "$evdir" && -d "$evdir" && -f "$evdir/g.out" && -f "$evdir/meta.txt" && "$(stat -c %a "$evdir" 2>/dev/null || stat -f %Lp "$evdir")" == 700 ]] && grep -q '^exit=1$' "$evdir/meta.txt"; then r=0; else r=1; fi
note "7ev1 failed grader check keeps g.out + meta in a 0700 dir named in the FAIL line" "$r" "evdir='$evdir' out: $evout"
evk2="$tmp/ev-keep-ok"; rm -rf "$evk2"
EVAL_LINT_KEEP="$evk2" bash "$here/lint.sh" "$tmp/l-good" >/dev/null 2>&1
if [[ ! -e "$evk2" ]] || [[ -z "$(ls -A "$evk2")" ]]; then r=0; else r=1; fi; note "7ev2 a passing lint keeps nothing" "$r" "kept: $(ls -A "$evk2" 2>/dev/null)"
m="$tmp/mut-keep"; rm -rf "$m"; mkdir -p "$m/lib"; cp "$here/lint.sh" "$m/"; cp "$here/lib/workdir.sh" "$here/lib/plandiff.py" "$here/lib/keepcell.py" "$m/lib/"
sed -i.bak 's/^keep_evidence() {$/keep_evidence() { return 0/' "$m/lint.sh"; rm -f "$m/lint.sh.bak"
if cmp -s "$m/lint.sh" "$here/lint.sh"; then r=1; else r=0; fi; note "7ev3 keep-step mutation applied" "$r" "sed changed nothing"
evk3="$tmp/ev-keep-mut"; rm -rf "$evk3"
evm="$(EVAL_LINT_KEEP="$evk3" bash "$m/lint.sh" "$tmp/l-ev" 2>&1)"
if [[ -d "$evk3" && -n "$(ls -A "$evk3")" ]]; then r=1; else r=0; fi; note "7ev4 mutant without the keep step keeps nothing (7ev1 would go RED)" "$r" "$evm"
# a mutation per rule, asserted applied: a copy of lint.sh + plandiff.py with ONE rule neutralised must let its violating task through
mutplan() { # id task want-rc-of-mutant sed-expression
  local m="$tmp/mut-$1"; rm -rf "$m"; mkdir -p "$m/lib"; cp "$here/lint.sh" "$m/"; cp "$here/lib/workdir.sh" "$here/lib/plandiff.py" "$m/lib/"
  sed -i.bak "$3" "$m/lib/plandiff.py"; rm -f "$m/lib/plandiff.py.bak"
  if cmp -s "$here/lib/plandiff.py" "$m/lib/plandiff.py"; then note "7$1 mutation applied" 1 "sed changed nothing"; return; fi
  local out rc; out="$(bash "$m/lint.sh" "$2" 2>&1)"; rc=$?
  if [[ $rc -eq 0 ]]; then r=0; else r=1; fi; note "7$1 mutant (rule off) lets its violating task through (lint rc 0)" "$r" "rc=$rc $(echo "$out" | tail -n 2 | tr '\n' ' ')"
}
mkplan "$tmp/p-dd" p-dd $'  - path: ../old.txt\n    action: modify\n  - path: old.txt\n    action: modify' "echo m >>old.txt"
lint_case "7am plan/diff RED: a plan path with .. is a finding" "$tmp/p-dd" 1 "absolute, holds '..' or resolves outside"
mkplan "$tmp/p-du" p-du "$PL_MOD"$'\n'"$PL_MOD" "echo m >>old.txt"
lint_case "7an plan/diff RED: a path listed twice is a finding" "$tmp/p-du" 1 "lists this path more than once"
mkplan "$tmp/p-md" p-md "$PL_MOD" "chmod +x old.txt"
lint_case "7ao plan/diff GREEN: a mode-only change counts as modify" "$tmp/p-md" 0 "plan matches diff"
mkplan "$tmp/p-sy" p-sy $'  - path: lnk\n    action: modify' "ln -sf nowhere lnk"
ln -s old.txt "$tmp/p-sy/prod-review/p-sy/fixture/lnk"
lint_case "7ap plan/diff GREEN: a (dangling) symlink retarget counts as modify" "$tmp/p-sy" 0 "plan matches diff"
mutplan o "$tmp/p-cx" 's/if p in head:/if False:/'
mutplan p "$tmp/p-cn" 's/elif not exists:/elif False:/'
mutplan q "$tmp/p-mu" 's/elif p not in changed or not exists:/elif False:/'
mutplan r "$tmp/p-dk" 's/            elif exists:/            elif False:/'
mutplan s "$tmp/p-un" 's/if p not in listed:/if False:/'
mutmsg() { # mutmsg id task sed msg: with the rule off the lint output must no longer carry the rule's message
  local m="$tmp/mut-$1" out; rm -rf "$m"; mkdir -p "$m/lib"; cp "$here/lint.sh" "$m/"; cp "$here/lib/workdir.sh" "$here/lib/plandiff.py" "$m/lib/"
  sed -i.bak "$3" "$m/lib/plandiff.py"; rm -f "$m/lib/plandiff.py.bak"
  if cmp -s "$here/lib/plandiff.py" "$m/lib/plandiff.py"; then note "7$1 mutation applied" 1 "sed changed nothing"; return; fi
  out="$(bash "$m/lint.sh" "$2" 2>&1)"; if [[ "$out" != *"$4"* ]]; then r=0; else r=1; fi; note "7$1 mutant (rule off) no longer reports it" "$r" "still reported"
}
mutmsg t "$tmp/p-dd" 's/^        if p.startswith(.\/.).*:$/        if False:/' "holds '..'"
mutplan u "$tmp/p-du" 's/        if p in seen:/        if False:/'
mutgreen() { # mutgreen id task sed: the mutant must turn a GREEN control task RED
  local m="$tmp/mut-$1"; rm -rf "$m"; mkdir -p "$m/lib"; cp "$here/lint.sh" "$m/"; cp "$here/lib/workdir.sh" "$here/lib/plandiff.py" "$m/lib/"
  sed -i.bak "$3" "$m/lib/plandiff.py"; rm -f "$m/lib/plandiff.py.bak"
  if cmp -s "$here/lib/plandiff.py" "$m/lib/plandiff.py"; then note "7$1 mutation applied" 1 "sed changed nothing"; return; fi
  bash "$m/lint.sh" "$2" >/dev/null 2>&1; if [[ $? -eq 1 ]]; then r=0; else r=1; fi; note "7$1 mutant turns the green control RED" "$r" "still green"
}
mutgreen v "$tmp/p-sy" 's/exists = os.path.lexists(full) and not os.path.isdir(full)/exists = os.path.isfile(full)/'
# 7t-7ak: the kept answer of a cell (lib/keepcell.py via run.sh). Every fake secret, path and address is BUILT HERE from pieces, so no
# secret-shaped literal sits in this file. A control (the real run.sh) must hold every check; a mutant copy of the harness with ONE
# rule off must break exactly its check.
KP_TOK="sk-""ab12cd34ef56ab12"; KP_HOME="/Users/""fakeperson/dev/proj"; KP_USER="fakeuser""x"; KP_ENV="envvalue-""zq9x7w3k"
KP_MAIL="bob.zed@""mail-example.com"; KP_PW="hunt""er2pw"; KP_QK="abc""123tk"; KP_TMP="/private/var/""folders/zz/abc/T/sbx.1"; KP_SPACE="/Users/""Aa Bb/dev/p"
KP_PEM="-----BEGIN ""RSA PRIVATE KEY----- MIIBOgIBAAJBAKj -----END ""RSA PRIVATE KEY-----"; KP_LANG="en_US.UTF""-8"
keepsetup() { # keepsetup <dir> : a task whose agent answer carries everything that must not survive, plus KEEPME, a common env value and a long tail
  local big; big="$(python3 -I -B -c 'print("tail" * 20000)')"
  KP_ANS="KEEPME $KP_TOK at $KP_HOME by $KP_USER env $KP_ENV mail $KP_MAIL url https://u:$KP_PW@localhost:8080/x?token=$KP_QK&b=1 $KP_PEM tmp $KP_TMP sp $KP_SPACE lang $KP_LANG $big"
  REF_OUT="$KP_ANS" mktask "$1" prod-review t-keep heldout jsonobj >/dev/null
  printf '#!/usr/bin/env bash\necho %s\nexit 0\n' "'{\"found\":1,\"findings\":[[\"defect\",\"blocker\",\"a.go\"]]}'" >"$1/prod-review/t-keep/grade.sh"
}
modeof() { python3 -I -B -c 'import os,sys;print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$1"; }
keepfile() { # keepfile <kept file> <run dir above cells> -> failing check ids on stdout (content, cap, perms of ONE kept file)
  local f="$1" rd="$2" bad=""
  grep -q KEEPME "$f" || bad="$bad answer-lost"
  grep -qF -- "$KP_TOK" "$f" && bad="$bad token"
  grep -qF -- "$KP_HOME" "$f" && bad="$bad home"
  grep -qF -- "fakeperson" "$f" && bad="$bad home-name"
  grep -qF -- "$KP_USER" "$f" && bad="$bad user"
  grep -qF -- "$KP_ENV" "$f" && bad="$bad env"
  grep -qF -- "$KP_MAIL" "$f" && bad="$bad mail"
  grep -qF -- "$KP_PW" "$f" && bad="$bad urlpw"
  grep -qF -- "$KP_QK" "$f" && bad="$bad query"
  grep -qF -- "MIIBOgIBAAJBAKj" "$f" && bad="$bad pem"
  grep -qF -- "sbx.1" "$f" && bad="$bad tmp"
  grep -qF -- "Bb" "$f" && bad="$bad spacehome"
  grep -qF -- "$KP_LANG" "$f" || bad="$bad common-env-rewritten"
  [[ "$(wc -c <"$f")" -le 65536 ]] || bad="$bad cap"
  tail -c 60 "$f" | grep -q "truncated at 65536 bytes" || bad="$bad marker"
  [[ "$(modeof "$f")" == 0o600 && "$(modeof "$rd/cells")" == 0o700 && "$(modeof "$rd")" == 0o700 ]] || bad="$bad perms"
  echo "${bad# }"
}
keepdirect() { # keepdirect <lib dir> <workroot>: lib/keepcell.py alone, on the answer text, under umask 000 and a fake environment
  local w="$2"; rm -rf "$w"; mkdir -p "$w"; keepsetup "$w/c"
  printf '%s' "$KP_ANS" >"$w/answer.txt"
  ( umask 000; env USER="$KP_USER" LANG="$KP_LANG" FAKE_SECRET_ENV="$KP_ENV" "$GUARD" python3 -I -B "$1/keepcell.py" "$w/answer.txt" "$w/res/cells/a.txt" 65536 )
  keepfile "$w/res/cells/a.txt" "$w/res"
}
keepcheck() { # keepcheck <eval-dir with run.sh> <workroot> -> prints failing check ids, rc 0 iff none
  local ed="$1" w="$2" res f bad="" row; res="$w/res.jsonl"; rm -rf "$w"; mkdir -p "$w"; keepsetup "$w/c"
  inroot
  ( umask 000; env USER="$KP_USER" LANG="$KP_LANG" FAKE_SECRET_ENV="$KP_ENV" STUB_MODE=solve STUB_SOLVE_CMD="$w/c/prod-review/t-keep/reference/solve.sh" EVAL_SKILLS_ROOT="$skills" \
    "$GUARD" bash "$ed/run.sh" --task "$w/c/prod-review/t-keep" --arm skill --host stub --rep 1 --out "$res" >/dev/null 2>&1 )
  f="$w/res/cells/t-keep__skill__1.txt"
  [[ -f "$f" ]] || { echo "kept-file-missing"; return 1; }
  bad="$(keepfile "$f" "$w/res")"
  row="$(cat "$res")"; [[ "$row" == *'"findings": [["defect", "blocker", "a.go"]]'* || "$row" == *'"findings":[["defect","blocker","a.go"]]'* ]] || bad="$bad triples"
  python3 -I -B -c 'import json,sys; sys.exit(0 if json.loads(sys.stdin.read()).get("cell_kept") is True else 1)' <<<"$row" || bad="$bad cellkept"
  echo "${bad# }"; [[ -z "${bad# }" ]]
}
keepblocked() { # the kept file cannot be written (its run dir is a plain file): the row must say cell_kept false, and still be written
  local ed="$1" w="$2" row; rm -rf "$w"; mkdir -p "$w"; keepsetup "$w/c"; : >"$w/res"; inroot
  env STUB_MODE=solve STUB_SOLVE_CMD="$w/c/prod-review/t-keep/reference/solve.sh" EVAL_SKILLS_ROOT="$skills" "$GUARD" bash "$ed/run.sh" --task "$w/c/prod-review/t-keep" --arm skill --host stub --rep 1 --out "$w/res.jsonl" >/dev/null 2>&1
  row="$(cat "$w/res.jsonl" 2>/dev/null)"
  python3 -I -B -c 'import json,sys; sys.exit(0 if json.loads(sys.stdin.read()).get("cell_kept") is False else 1)' <<<"$row" 2>/dev/null
}
kp="$(keepdirect "$here/lib" "$tmp/kp-dir" 2>&1)"; note "7t0 keepcell.py alone holds every check (content, cap, perms)" "$([[ -z "$kp" ]] && echo 0 || echo 1)" "bad: $kp"
kp="$(keepcheck "$here" "$tmp/kp-ctl" 2>&1)"; note "7t kept answer GREEN: file present, none of token/home/user/secret-env/mail/url password/query secret/PEM/tmp path/spaced home, common env value kept, capped with marker, perms 0600/0700 under umask 000, triples and cell_kept true in the row" "$([[ -z "$kp" ]] && echo 0 || echo 1)" "bad: $kp"
keepblocked "$here" "$tmp/kp-blk"; note "7ab cell_kept is false in the row when the kept file cannot be written" $? "no cell_kept=false"
keepmut() { # keepmut <id> <file-in-copy> <sed> <want failing id>
  local m="$tmp/kp-mut-$1" out
  rm -rf "$m"; mkdir -p "$m/ed"; cp -R "$here/run.sh" "$here/lib" "$here/hosts" "$m/ed/"
  sed -i.bak "$3" "$m/ed/$2"; rm -f "$m/ed/$2.bak"
  if cmp -s "$here/$2" "$m/ed/$2"; then note "7$1 mutation applied" 1 "sed changed nothing in $2"; return; fi
  if [[ "$4" == blocked ]]; then keepblocked "$m/ed" "$m/w"; if [[ $? -ne 0 ]]; then r=0; else r=1; fi; note "7$1 mutant RED on the blocked-write case" "$r" "still green"; return; fi
  if [[ "$2" == lib/keepcell.py ]]; then out="$(keepdirect "$m/ed/lib" "$m/w" 2>&1)"; else out="$(keepcheck "$m/ed" "$m/w" 2>&1)"; fi
  if [[ "$out" == *"$4"* ]]; then r=0; else r=1; fi; note "7$1 mutant RED on '$4'" "$r" "got: $out"
}
keepmut u lib/keepcell.py 's/text = text.replace(v, "\[ENV\]")/pass/' env
keepmut v lib/keepcell.py 's/text = HOMES.sub("\[HOME\]", text)/pass/' home-name
keepmut w lib/keepcell.py 's/        text = rx.sub(/        text = text if True else rx.sub(/' token
keepmut x lib/keepcell.py 's/    if len(data) > cap:/    if False:/' cap
keepmut y lib/keepcell.py 's/text = text.replace(v, "\[ENV\]")/pass/; s/if len(n) >= 3/if False/' user
keepmut z run.sh 's|keepcell.py" "\$outf"|keepcell.py" /dev/null|' answer-lost
keepmut aa lib/keepcell.py 's/text = EMAIL.sub("\[EMAIL\]", text)/pass/' mail
keepmut ab2 lib/keepcell.py 's/text = PEM.sub("\[PEM\]", text)/pass/' pem
keepmut ac lib/keepcell.py 's/^    text = URL_USERINFO.sub.*$/    pass/' urlpw
keepmut ad lib/keepcell.py 's/^    text = QUERY.sub.*$/    pass/' query
keepmut ae lib/keepcell.py 's/text = SANDBOX.sub("\[TMP\]", text)/pass/' tmp
keepmut af lib/keepcell.py 's/{0,2}(?=\/)/{0,0}(?=\/)/' spacehome
keepmut ag lib/keepcell.py 's/if SECRET_NAME.search(k) and /if /' common-env-rewritten
keepmut ah lib/keepcell.py 's/0o600/0o644/g' perms
keepmut ai run.sh 's/&& cell_kept=true/\&\& true/' cellkept
keepmut aj run.sh 's/^cell_kept=false$/cell_kept=true/' blocked
kp="$(kpdirect "$here/lib" "$tmp/kpd-ctl" 2>&1)"; note "7al keepcell.py: a long file path survives, a 40-hex and a long base64-looking token are redacted, MONKEY_MODE=true and a short value under a secret name stay, API_KEY's value goes, an existing file is refused (rc 3), an empty answer writes '# no answer: <reason>'" "$([[ -z "$kp" ]] && echo 0 || echo 1)" "bad: $kp"
kp="$(kpnames "$here" "$tmp/kpn-ctl" 2>&1)"; note "7am run.sh: 't-a b' and 't-a_b' keep two cells, a rerun of one triple is refused (cell_kept false), --out res.txt still keeps cells, a timed-out cell's file says '# no answer: timeout'" "$([[ -z "$kp" ]] && echo 0 || echo 1)" "bad: $kp"
# 7o-7p: prod-curate refactor-corpus floor (lint.sh a0): a fixture with fewer than 5 revisions is refused, 5 passes
mkcur() { local d; d="$(mktask "$1" prod-curate "$2" heldout good)"; for i in $(seq 1 "$3"); do mkdir -p "$d/fixture/refactor_corpus/ref-0$i"; done; }
mkcur "$tmp/c-ok" c-ok 5
lint_case "7o lint GREEN: prod-curate fixture with 5 refactor revisions" "$tmp/c-ok" 0 "lint: ok"
mkcur "$tmp/c-short" c-short 3
lint_case "7p lint RED: prod-curate fixture with 3 refactor revisions" "$tmp/c-short" 1 "refactor_corpus has 3 revision(s)"
keep_after="$(ls -A "$repo_keep" 2>/dev/null | sort | tr '\n' ' ')"
if [[ "$keep_before" == "$keep_after" ]]; then r=0; else r=1; fi; note "7ev5 the selftest's failing lint cases leave the repo's .eval-lint-failures untouched" "$r" "before='$keep_before' after='$keep_after'"
# 7sh: lint.sh --shard I/N (CI runs one leg per shard, Makefile EVAL_LINT_N): the shards together run every task EXACTLY once. Fixture corpus of 7 tasks in two
# skills (each with a heldout task); N=3. lshard <lint dir> -> failing ids: a shard that exits non-zero (red), a task run by no shard (miss) or by two (dup), a
# shard that ran nothing (idle), a bad spec that did not exit 2 (spec). The mutants drop a task (the one at position 3) and duplicate one.
lshard() { # lshard <dir holding lint.sh + lib> <corpus> -> failing ids
  local d="$1" c="$2" bad="" i out rc all="" n=0 u
  for i in 0 1 2; do
    out="$(bash "$d/lint.sh" --shard "$i/3" "$c" 2>&1)"; rc=$?
    [[ $rc -eq 0 ]] || bad="$bad red$i"
    u="$(printf '%s\n' "$out" | sed -n 's/^lint-shard-ran: //p')"; [[ -n "$u" ]] || bad="$bad idle$i"
    all="$all"$'\n'"$u"
  done
  all="$(printf '%s\n' "$all" | grep . | sort)"; n="$(printf '%s\n' "$all" | grep -c . || true)"
  [[ "$(printf '%s\n' "$all" | uniq -d | grep -c . || true)" == 0 ]] || bad="$bad dup"
  [[ "$all" == "$(printf '%s\n' prod-review/s-1 prod-review/s-2 prod-review/s-3 prod-review/s-4 prod-spec/s-5 prod-spec/s-6 prod-spec/s-7 | sort)" ]] || bad="$bad miss(ran $n of 7)"
  bash "$d/lint.sh" --shard 3/3 "$c" >/dev/null 2>&1; [[ $? -eq 2 ]] || bad="$bad spec"
  echo "${bad# }"
}
lsh="$tmp/lsh"; rm -rf "$lsh"; mkdir -p "$lsh"
for i in 1 2 3 4; do mktask "$lsh/c" prod-review "s-$i" "$([[ $i -eq 1 ]] && echo heldout || echo dev)" good >/dev/null; done
for i in 5 6 7; do mktask "$lsh/c" prod-spec "s-$i" "$([[ $i -eq 5 ]] && echo heldout || echo dev)" good >/dev/null; done
kp="$(lshard "$here" "$lsh/c")"; note "7sh lint.sh --shard 0/3, 1/3, 2/3 together run each of 7 fixture tasks exactly once, every shard runs some, exit 0, and 3/3 is refused (exit 2)" "$([[ -z "$kp" ]] && echo 0 || echo 1)" "$kp"
for m in "drop:s/(( (checked - 1) % shard_n != shard_i ))/(( (checked - 1) % shard_n != shard_i || checked == 3 ))/:miss" "dup:s/(( (checked - 1) % shard_n != shard_i ))/(( (checked - 1) % shard_n > shard_i ))/:dup"; do
  mid="${m%%:*}"; rest="${m#*:}"; want="${rest##*:}"; sedx="${rest%:*}"
  rm -rf "$lsh/m-$mid"; mkdir -p "$lsh/m-$mid"; cp -R "$here/lint.sh" "$here/promotion-check.sh" "$here/lib" "$lsh/m-$mid/"
  sed -i.bak "$sedx" "$lsh/m-$mid/lint.sh"; rm -f "$lsh/m-$mid/lint.sh.bak"
  if cmp -s "$here/lint.sh" "$lsh/m-$mid/lint.sh"; then note "7sh-$mid mutation applied" 1 "sed changed nothing"; continue; fi
  kp="$(lshard "$lsh/m-$mid" "$lsh/c")"; if [[ "$kp" == *"$want"* ]]; then r=0; else r=1; fi; note "7sh-$mid mutant lint.sh (a shard $([[ $mid == drop ]] && echo drops a task || echo double-runs a task)) is RED on '$want'" "$r" "got: $kp"
done
# 7ln: every lint failure prints the evidence line `<file>:<line>: <rule>: <reason>` after its FAIL line (a red eval lint must be diagnosable from a CI log),
# one case per failure class on a planted bad fixture; exit codes are the 7a-7f cases' (unchanged). A mutant lint.sh without the evidence printf is RED.
ln_case() { # name root want_rc ERE-for-the-evidence-line
  local out rc; out="$(bash "$here/lint.sh" "$2" 2>&1)"; rc=$?
  if [[ $rc -eq $3 ]] && grep -Eq -- "$4" <<<"$out"; then r=0; else r=1; fi; note "$1" "$r" "rc=$rc want=$3, wanted /$4/ in: $(echo "$out" | tail -n 4 | tr '\n' ' ')"
}
# missing key
mktask "$tmp/ln-key" prod-review t-key heldout good >/dev/null
python3 -I -B -c 'import json,sys; p=sys.argv[1]; t=json.load(open(p)); del t["kind"]; json.dump(t,open(p,"w"),indent=2)' "$tmp/ln-key/prod-review/t-key/task.json"
ln_case "7ln1 key missing: evidence line names task.json:<line>: task-json-key-missing" "$tmp/ln-key" 1 "task\.json:[0-9]+: task-json-key-missing: task\.json missing key 'kind'"
# wrong type on a pretty-printed task.json: the line is the key's own line, the value is a bare number (never a string)
mktask "$tmp/ln-type" prod-review t-type heldout good >/dev/null
python3 -I -B -c 'import json,sys; p=sys.argv[1]; t=json.load(open(p)); t["timeout_s"]=-5; json.dump(t,open(p,"w"),indent=2)' "$tmp/ln-type/prod-review/t-type/task.json"
want_ln="$(grep -n '"timeout_s"' "$tmp/ln-type/prod-review/t-type/task.json" | head -n 1 | cut -d: -f1)"
ln_case "7ln2 wrong type: evidence line carries the key's own line ($want_ln) and the value" "$tmp/ln-type" 1 "task\.json:$want_ln: task-json-key-type: task\.json key 'timeout_s' has the wrong type/value \[value=-5\]"
# a string value is never echoed (could be secret-shaped): only its type
mktask "$tmp/ln-sec" prod-review t-sec heldout good >/dev/null
python3 -I -B -c 'import json,sys; p=sys.argv[1]; t=json.load(open(p)); t["timeout_s"]="ghp_PLANTEDNOTASECRET0000000000000000000"; json.dump(t,open(p,"w"))' "$tmp/ln-sec/prod-review/t-sec/task.json"
secout="$(bash "$here/lint.sh" "$tmp/ln-sec" 2>&1)"; if grep -q 'value=<str>' <<<"$secout" && ! grep -q 'PLANTEDNOTASECRET' <<<"$secout"; then r=0; else r=1; fi; note "7ln3 a string value is printed as its type only, never the value" "$r" "$(echo "$secout" | tail -n 3 | tr '\n' ' ')"
mktask "$tmp/ln-leak" prod-review t-leak heldout good "Please run prod-review on this repo." >/dev/null
ln_case "7ln4 skill leak: task.json:<line>: prompt-names-skill" "$tmp/ln-leak" 1 "task\.json:[0-9]+: prompt-names-skill: prompt names the skill 'prod-review'"
mktask "$tmp/ln-vac" prod-review t-vac heldout always0 >/dev/null
ln_case "7ln5 vacuous grader: grade.sh:<line>: grader-not-red" "$tmp/ln-vac" 1 "t-vac/grade\.sh:[0-9]+: grader-not-red: grader exit 0 on the UNSOLVED"
mktask "$tmp/ln-nev" prod-review t-nev heldout always1 >/dev/null
ln_case "7ln6 grader always red: grade.sh:<line>: grader-not-green" "$tmp/ln-nev" 1 "t-nev/grade\.sh:[0-9]+: grader-not-green: grader exit 1 on the REFERENCE"
mktask "$tmp/ln-nohold" prod-review t-dev dev good >/dev/null
ln_case "7ln7 no heldout: <skill dir>:<line>: heldout-missing" "$tmp/ln-nohold" 1 "prod-review:[0-9]+: heldout-missing: no heldout task for this skill"
mktask "$tmp/ln-var" prod-review t-var heldout good >/dev/null
mkdir -p "$tmp/ln-var/prod-review/t-var/prompt.variants"; echo "too short" >"$tmp/ln-var/prod-review/t-var/prompt.variants/v1.md"
ln_case "7ln8 variant: prompt.variants/v1.md:<line>: variant-short" "$tmp/ln-var" 1 "prompt\.variants/v1\.md:[0-9]+: variant-short: variant v1 is shorter than 40 characters"
mktask "$tmp/ln-nox" prod-review t-nox heldout good >/dev/null; chmod -x "$tmp/ln-nox/prod-review/t-nox/grade.sh"
ln_case "7ln9 grade.sh not executable: grade.sh:<line>: task-script-missing" "$tmp/ln-nox" 1 "t-nox/grade\.sh:[0-9]+: task-script-missing: grade\.sh missing or not executable"
# mutant: the evidence printf removed -> the same planted fixtures lose their evidence line (RED), the FAIL line and the exit code stay
m="$tmp/mut-lnev"; rm -rf "$m"; mkdir -p "$m/lib"; cp "$here/lint.sh" "$m/"; cp "$here/lib/workdir.sh" "$here/lib/plandiff.py" "$here/lib/keepcell.py" "$m/lib/"
sed -i.bak "/^  printf '        %s:%s: %s: %s%s/d" "$m/lint.sh"; rm -f "$m/lint.sh.bak"
if cmp -s "$m/lint.sh" "$here/lint.sh"; then r=1; else r=0; fi; note "7ln10 evidence-drop mutation applied" "$r" "sed changed nothing"
mout="$(bash "$m/lint.sh" "$tmp/ln-key" 2>&1)"; mrc=$?
if [[ $mrc -eq 1 && "$mout" == *"missing key 'kind'"* ]] && ! grep -Eq "task\.json:[0-9]+: task-json-key-missing" <<<"$mout"; then r=0; else r=1; fi; note "7ln11 mutant lint.sh (no evidence line) loses the file:line:rule line; FAIL line and exit 1 stay, so 7ln1 is RED on it" "$r" "rc=$mrc $(echo "$mout" | tail -n 3 | tr '\n' ' ')"
