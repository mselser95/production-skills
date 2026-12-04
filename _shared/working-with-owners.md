# Working with the people who own the spec

Load this when the task talks to spec owners, shows UI to a reviewer, or sets
CI policy. Each rule exists because skipping it cost a real miss.

## 1. Asking and answering, in the team's chat and the tracker

- **One question per top-level message**, addressed to the spec owner by name.
  Offer lettered options, at most three. State which one you ASSUMED, record it
  as a numbered assumption with the change that undoes it, and keep building on
  it. Never block on the answer.
- **Answers arrive in threads.** A channel listing hides thread replies and
  search is unreliable. Every watch cycle, read the thread of EVERY open
  question, plus any thread whose reply count or latest reply moved. Only then
  may you say "nothing new". Skipping this once hid many answers for hours.
- **Reply in the thread, short and plain**: ONE line on what you understood
  and what you will change. Check any statement about what is built against the main branch
  first; an unchecked claim is a correction you will owe.
- **An answer replaces the assumption.** Record it as a numbered decision with
  the owner's words quoted, in the tracker and in the repo's decisions file.
  Change the code, then confirm in the same thread once it has landed, naming
  two independent checks.
- **One tracker comment per landing**: what was built, the evidence (a real-binary
  or real-browser test and its mutations RED), the review result, and what is NOT proven. Mark an item done only after it is on the
  main branch, never in the same batch as the push.
- **Correct yourself in the open.** Edit any unverified comment to say so.
- **Write for a non-engineer**: no internal ids without a gloss. Partly met is
  not met.

## 2. No UI is shown before the design system is approved

Build the design system first, as the component catalog (the template's
gallery, or any component-catalog tool): tokens, components, states. A named
human approves that catalog explicitly. Until then no screen is shown, posted
or linked, however finished. After approval, show only complete flows, and only when the reviewer
asks. Screens shown one by one on an unapproved system get rejected wholesale
and end the review channel.

## 3. CI is very fast; progress comes first

- **Push CI runs only instant checks**: build, static analysis, cached unit
  tests, about 5 % of the suite or less. Never disable the test cache.
- **Heavy checks run on a schedule, and on demand each time about fifty more
  acceptance scenarios pass**: exhaustive walks, held-out runs, system and
  end-to-end suites, race, fuzz, load, stress, soak. Run them in the
  background while work continues; reopen any scenario they turn red.
- **Mark a scenario done on local evidence**: its own real-binary assertion
  passes and its own mutation goes RED. Assume what already worked still does.
- **Independent review only for three kinds of change**: who may do what, the
  integrity of a figure, and data leaving a service. Review every fix round of
  those; everything else lands without review.
- **The landing step runs all the UNIT tests of every unit that depends on the
  one you changed**, not a subset of its packages. This is still instant-class
  work, consistent with "push CI runs only instant checks"; the heavy suites
  stay on the schedule. Regressions reached main when only the core packages
  were run.
