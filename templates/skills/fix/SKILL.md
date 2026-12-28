---
description: Fixes a small, well-understood bug on a recorded failing test and one review, without the plan phase. Use for a bug confined to one to three files with no security, data or dependency impact.
disable-model-invocation: true
argument-hint: [what is broken]
allowed-tools: Bash(git status *) Bash(git diff *) Bash(git log *) Bash(git blame *) Bash(bash .claude/scripts/gate.sh *) Bash(bash .claude/scripts/risk.sh) Bash(bash .claude/scripts/risk.sh *)
---

Bug: $ARGUMENTS

Tree: !`git status --short 2>/dev/null | head -20`

The lane skips the plan, not the proof. The failing test, the file limit and
the review all still apply. Work in this session: dispatch **one** agent in
total, the reviewer in step 4.

## Does it belong here?

Yes, when the cause is understood, the fix sits in one to three existing files,
and the correct behaviour is not in dispute.

Send it to the full pipeline (`/feature`, or the `conductor` agent where there
is no `/feature`) when it touches any of these, however small the diff:

- authentication, authorisation, sessions, secrets or cryptography
- payments or billing
- how data is queried, scoped to an owner or tenant, or stored; any migration
- a dependency, or a public API or event contract
- a design question, or a cause you cannot explain

`gate.sh fix` refuses paths that say so by name, and `advance verify` reads the
changed lines and refuses the rest it recognises. Both are pattern matches, so
the judgement is still yours, and step 4 checks it.

## Steps

1. **Diagnose.** Find the cause, not the symptom. Write
   `docs/handoff/<date>-fix-<slug>.md`, a few lines: what breaks, why, the
   files to change, and what is out of scope. Add where it came from: `git blame`
   the wrong lines, and match that commit to a `docs/specs/<slug>/`. Use
   `before` if it is older than the pipeline, `unknown` if you cannot tell. Ask
   me who found it if I have not said.
2. **Red.** Write the test that fails for the reported reason, then record it:

   ```bash
   bash .claude/scripts/gate.sh idle     # only if the tree is clean and no slice is in flight
   bash .claude/scripts/gate.sh test --red-cmd "<the narrow test command>"
   bash .claude/scripts/gate.sh scope "<exact files the fix may touch>"
   ```

   **Stop.** Show me the cause, the failing line and the file list, and ask me
   to send `approve fix`. The gate stays shut until I do. Changing the test or
   the files after that needs a new approval.
3. **Fix.**

   ```bash
   bash .claude/scripts/gate.sh fix --problem "<what breaks, and what is out of scope>" \
     --found-by client|production|qa|developer --from <slug|before|unknown> \
     [--missed plan|test|review|risk-check]
   ```

   `--missed` is the phase that should have caught it. Leave it out rather than
   guess: these answers are what `outcomes.sh` reports.

   Change only what turns the test green. No refactor on the side. Then run the
   project's full test command once, and:

   ```bash
   bash .claude/scripts/gate.sh advance verify
   ```

   If it refuses because the diff touches a risk area, stop and show me
   `bash .claude/scripts/risk.sh`. Do not reword the code to get past it.

4. **Review.** Dispatch `code-reviewer` if this install has it, otherwise
   `reviewer`. Brief it: there is no `plan.md`; judge the diff against the fix
   note; no other reviewer was dispatched, so security is its lens too; and
   **any item on the list above found in the diff is a BLOCKER**. It returns
   findings in its reply and writes no file.
5. **Close.** Fix a BLOCKER through `gate.sh advance create`, then
   `advance verify` again. A BLOCKER that says the change does not belong in
   this lane goes to the full pipeline, not through another round here. With
   none left, add the outcome to the fix note, report, and run
   `bash .claude/scripts/gate.sh idle`.

If the gate refuses the scope, or the fix needs a fourth file, that is the
answer. Stop and say so; do not split the change to fit.
