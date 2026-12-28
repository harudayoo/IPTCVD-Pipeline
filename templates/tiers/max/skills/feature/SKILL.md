---
description: Runs a change through the Idea, Plan, Test, Create, Verify, Document pipeline one gate at a time. Use to start any feature, bug fix, or non-trivial change.
disable-model-invocation: true
argument-hint: [description of the change]
allowed-tools: Bash(git status *) Bash(git diff *) Bash(git log *) Bash(cat .claude/state/gate.json) Bash(bash .claude/scripts/gate.sh *) Bash(bash .claude/scripts/risk.sh) Bash(bash .claude/scripts/risk.sh *) Bash(bash .claude/scripts/layout-map.sh) Bash(bash .claude/scripts/layout-map.sh *)
---

Feature: $ARGUMENTS

Gate: !`cat .claude/state/gate.json 2>/dev/null || echo '{"phase":"idle"}'`
Tree: !`git status --short 2>/dev/null | head -20`

Hand this to the `conductor` agent. It owns phase order and the gate file; it
never writes application code.

## Protocol

Run **exactly one phase per turn**, then stop and report which gate needs my
approval. Never skip forward. Never combine phases.

| Phase | Owner | Artifact required before the gate closes |
|---|---|---|
| 1 · idea | `product-analyst` | `docs/specs/<slug>/idea.md` — problem, scope, EARS acceptance criteria, no open questions |
| 2 · plan | `system-architect`, then `red-team-critic` | `plan.md` with a module map + `critique.md` with every BLOCKER and MAJOR resolved or explicitly accepted |
| 3 · test | `test-designer` | `acceptance.md` + `evidence/tests-red.txt` showing the new tests failing **for the right reason** |
| 4 · create | `backend-engineer`, `frontend-engineer` — one owner per file set | `evidence/tests-green.txt`, diff touching only files the plan named |
| 5 · verify | `code-reviewer`, `security-auditor`, `qa-runner` — dispatched **in parallel**, all read-only | `verification.md`, zero BLOCKERs, browser evidence |
| 6 · document | `doc-writer` | updated `docs/` + `docs/handoff/<date>-<slug>.md` + `layout-map.sh` re-run |

## Advancing the gate

Phase transitions go through `gate.sh`, never by writing `gate.json` by hand.
Writing `{"phase":"create"}` directly sets the phase and **erases** the slice's
`problem` and `red` notes, so the gate slams shut on a change that had answered
everything correctly — and the error appears one phase later than the mistake.

```bash
bash .claude/scripts/gate.sh next            # what is missing, and the next command

bash .claude/scripts/gate.sh plan --slug <slug>   # phases that keep source blocked
bash .claude/scripts/gate.sh test
bash .claude/scripts/gate.sh scope "<plan.md's Scope: line>"   # the file map, enforced

bash .claude/scripts/gate.sh create \
  --problem "<what breaks, and what is out of scope>" \
  --red     "<the test that fails NOW, with its failure line, or n/a: why>" \
  [--reuse "<reuse X / extend X / new because X cannot Y>"] \
  [--deps  "<what you checked first, and why it does not cover this>"] \
  [--found-by client|production|qa|developer --from <slug|before|unknown>]   # bug fixes

bash .claude/scripts/gate.sh advance verify  # carries the notes forward
bash .claude/scripts/gate.sh advance document
bash .claude/scripts/gate.sh idle            # re-arms the gate for the next change
```

Opening the gate is the TEST phase's job, because the TEST phase is what
produces the evidence `--red` wants. `--reuse` is demanded only when the change
creates a file under a declared shared surface, `--deps` only when it edits a
dependency manifest; the hook names the file that triggered it.

`--reuse` asks whether something already does this job, not whether something
looks similar. Reuse shared *policy*, such as an auth check or a pricing rule.
Two components that only share a shape are not a reason to extract a helper.
Copy once or twice first; see `.claude/rules/architecture.md`.

The final `idle` matters more than it looks: a gate left open stops guarding
anything, and the next change — possibly next session — silently skips the plan
requirement. The Stop hook nudges, and CI fails if it is ever committed open.

Never edit `.claude/state/gate.json` yourself: the settings deny it. `gate.sh`
holds the slice's name and notes, and logs every transition.


## Approvals

Only I can approve, by sending a message that says just that: `approve plan`,
`approve verify`. A hook records who, when and the exact content. Nothing you
can run does it, so when a gate is waiting, show me the artifact and ask. The
gate refuses to leave PLAN or VERIFY without one, and editing an approved file
ends its approval. "Looks good" is not recorded; ask for the exact words.

## Risk areas

`gate.sh advance verify` reads the diff's changed lines and names any sensitive
area it touches: auth, payments, personal data, data access, migrations,
endpoints, code execution, secrets, dependencies. It also names what may not
hold up under load: `unbounded-read`, `call-in-loop`, `no-timeout`. Judge those
against the plan's **Scale** line. When it names none, verify as usual. When it
does:

- Brief `security-auditor` to run `bash .claude/scripts/risk.sh` and answer
  every question it prints, on top of its normal audit.
- Record the answers in `verification.md`, one line per area, in the form
  `risk.sh` prints. `PASS` must cite the `file:line` that makes it safe.
  `n/a` must say why, and is a fair answer to a false match.
- Show me those lines when you ask for approval. `gate.sh advance document`
  refuses while an area is unanswered or a BLOCKER is open. It cannot judge
  whether an answer is true; you and I do that.

## Debate escalation

Run `/debate` before approving the plan when the change touches authentication
or authorisation, payments, a destructive migration, a public API contract, PII
handling, or rate limiting — or when two agents disagree. Do not average two
answers; run the rubric and let the judge decide.

## Delegation briefing template

Subagents start with an empty context and cannot see this conversation. Every
delegation must include:

    TASK: <one imperative sentence>
    SPEC: docs/specs/<slug>/plan.md — read this first
    SCOPE: you may modify only <explicit glob list>
    CONTRACT: <the interface or acceptance criterion being satisfied>
    CONTEXT YOU NEED: <3-6 bullets, including file paths already discovered>
    ALSO DISPATCHED: <verify only: the other reviewers running on this diff>
    DONE MEANS: <the artifact path that must exist>
    DO NOT: <2-3 things that would make this a rejected result>

Before dispatching the plan phase, run
`bash .claude/scripts/layout-map.sh --check` and regenerate the map if it says
stale. The planning agent reads it and has no shell to check it with.

The CONTEXT line is the money line. Every file path handed over is a search the
subagent does not run.

## Holding the build to the plan

The plan's `Scope:` line is recorded with `gate.sh scope` before the test
phase, and from then on the gate refuses any source edit outside it. During
CREATE, brief **one execution slice at a time**, pasting the slice from
`plan.md` verbatim. If an agent reports a file outside the plan's file map,
amend the plan, get it approved again, then re-record the scope — never widen the scope to let
one edit through. Every scope change is logged and checked at VERIFY.

## Gate discipline

- A summary in chat is not an artifact. Verify the file exists and is non-empty
  before advancing.
- Run `red-team-critic` **once** per feature. Re-running it signals a rushed plan.
- Findings that become work re-enter at phase 3, not phase 4. A bug fix gets a
  failing test first.
- If an agent reports completion without its artifact, reject and re-dispatch
  naming the missing file.
- After phase 2 and after phase 4, tell me to run `/clear` before continuing.
