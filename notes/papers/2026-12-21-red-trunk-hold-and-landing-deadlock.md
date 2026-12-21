# Red-trunk hold and landing deadlock: when "stop the line" has no one left to restart it (2026-12-21)

Question: a hold that refuses every push while trunk is red is standard practice. What happens when the only fix sits
behind an ownership boundary the agents cannot cross, and what rules keep the hold from becoming a deadlock? Sources
are cited from memory; nothing was fetched this session, so URLs are omitted and uncertain details are marked
(unverified). The queue mechanics are in
`notes/papers/2026-12-15-merge-queues.md`; this note does not repeat them and covers only the red-trunk case. Related:
`notes/papers/2026-12-13-semantic-merge-conflicts.md` (sticky red: most red heads came from pushing onto an already red
master, not from the combination) and `notes/cycles/2026-12-14-master-reds-postmortem.md` (the earlier master reds and
how they were recovered).

## 1. Case study
- Master has been red since 388940f0 (a merge of master into the eval-provenance branch): the stub-contract selftest,
  selftests shard 29 (g29).
- The pre-push guard refuses every push while the newest concluded master run is red. Only a push that fixes that red
  may set `PREPUSH_RED_MASTER=fix`, and the landing preflight exits rc=4 otherwise.
- The fix exists (p347, cc761f61) and was measured: the provenance attestation embeds commit messages, so the secret
  scan went red on content foreign to the image. But it edits `.github/workflows/pr.yaml` (comments plus
  `provenance: false`), and the write mask lets only a human edit `.github/**`. It also touches an existing fixture.
- Result: 30+ validated branches (18 in the train, each proven alone with 0 conflicts) are parked. The hold did its
  job on day one and has been a deadlock since: the line is stopped and the only person who can restart it is not on it.

## 2. Sources
1. Ohno, "Toyota Production System: Beyond Large-Scale Production" (1988), and Liker, "The Toyota Way" (2004).
   Jidoka and the andon cord: any worker stops the line on a defect, and the line restarts only after the cause is
   addressed. The cord is paired with a team leader who answers it within a takt interval (unverified detail).
2. Winters, Manshreck, Wright, "Software Engineering at Google" (2020), ch. 23: a broken trunk is fixed or rolled
   back first; TAP flags the culprit change. Auto-rollback thresholds in TAP (unverified).
3. Memon et al., "Taming Google-Scale Continuous Testing", ICSE-SEIP 2017: culprit finding by bisecting the
   changes between the last green and the first red. Numbers (unverified).
4. Ananthanarayanan et al., "Keeping Master Green at Scale", EuroSys 2019: the queue keeps trunk green by
   construction, so the red-trunk case never arises except through a gate gap or flaky check.
5. Fowler, "Continuous Integration" (2006, revised 2024): "fix broken builds immediately", and a broken build is
   fixed by either fixing forward or reverting, whichever is faster. Revision details (unverified).
6. Beyer, Jones, Petoff, Murphy, "Site Reliability Engineering" (2016), ch. 13-14 on escalation: an incident
   needs a named responder with authority to act, and an unreachable owner triggers a defined next-in-line.
7. Perrow, "Normal Accidents" (1984), tight coupling: a safety interlock without a bypass path can itself be
   the cause of an extended outage. Applied by analogy here (unverified fit).

## 3. What the works agree on
- The stop is correct and cheap in the first minutes; its cost grows with every parked change behind it (1, 2, 5).
- Stopping and restarting are separate duties. Andon pairs the cord with someone empowered to answer it (1, 6).
- Revert-first is the default recovery: restoring the last green is faster and safer than diagnosing under pressure,
  and culprit finding makes the revert target mechanical (2, 3, 5).
- Fix-forward is allowed only when the fix is smaller or surer than the revert and is itself gated (5).
- The restore path must not need the very resource that is broken or restricted (7).

## 4. Revert-first versus fix-forward lane
- Revert-first wins when the culprit is one commit and the revert is a clean inverse. Here 388940f0 is a merge of
  master into a branch, so the revert is a merge revert (mainline choice, loses the branch's content) and the
  culprit's work was valid on its branch; a revert would also re-red whatever depended on it (unverified).
- Fix-forward wins when the cause is a harness fault, as here. Its risk is that the override lands past a NEW red
  caused by someone else; our rule limits the override to the push that fixes the current red.
- A strict hold with no fix-forward lane makes recovery depend on exactly the commits the hold blocks; a lane with no
  verification becomes the general bypass. The lane must be defined by what the commit does to the failing check.

## 5. Ownership boundaries as single points of human dependency
- The write mask correctly keeps agents off `.github/**`, ratified specs and existing tests. It is a safe default
  and a design cost: any red whose fix lies inside the mask has a human in its critical path.
- Failure modes seen here: the dependency was disclosed late (the `.github` edit was told to the owner after the
  branch had been waiting), the question reached the owner as one of 14 in a list, and nothing aged or escalated.
- Source 6's lesson applies: a human gate needs a named responder, a response-time target, and a next-in-line when
  the responder is away. Today there is none, so the restart time is unbounded.

## 6. Recommendations (each testable)
1. Red-master fix lane, defined by effect: a push may bypass the hold only if the pushed tree turns the same failing
   check green and touches no other protected path. Test: a fixture where master is red on check X; a commit that
   turns X green is accepted; a commit that leaves X red, or fixes X and edits an unrelated gate, is refused.
2. Auto-revert of the culprit after a bounded red window: when the newest concluded run has been red longer than a
   limit and culprit finding names one commit with a clean inverse, the landing tool prepares the revert on a branch
   for the lane in rule 1. Test: a fixture trunk with one bad commit yields a revert tree whose check is green; a
   merge-commit culprit is reported as "no clean revert", not reverted.
3. Pre-authorise the human-only path: when the fix touches the write mask, the preflight emits one ready-to-run,
   hash-pinned request (diff, the check it fixes, the measured cause) and records the time it was raised. Test: a
   fixture fix editing `.github/**` produces the request file and exits with a distinct code, not rc=4.
4. Age the hold: every day master is red the status line and STATE.md count parked branches and hours red, and past a
   limit the request is the first item to the owner, not entry N of a list. Test: a stubbed 24 h red master makes
   the report print the escalation line.
5. Disclose protected-path edits at branch creation, not at landing: a branch whose diff reaches the mask is labelled
   at its first commit. Test: a branch editing `.github/**` fails the dispatch checklist unless the label is present.
