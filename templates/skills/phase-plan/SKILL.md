---
description: Runs the PLAN phase — architecture, contracts, data design, threat model and the adversarial critique that must clear before any code is written. Use after the IDEA gate is approved.
disable-model-invocation: true
allowed-tools: Bash(git status *) Bash(git diff *) Bash(git log *) Bash(cat .claude/state/gate.json) Bash(bash .claude/scripts/gate.sh *) Bash(bash .claude/scripts/layout-map.sh) Bash(bash .claude/scripts/layout-map.sh *)
---

Gate: !`cat .claude/state/gate.json 2>/dev/null || echo '{"phase":"idle"}'`

## Owner

`system-architect`, drawing on the specialists the surface actually demands.
Do not run all six on a two-file change — each one is a fresh context window.

| Draw in | When |
|---|---|
| `data-architect` | the change touches schema, indexes or retention |
| `api-designer` | the change touches an API boundary |
| `ui-designer` | the change has a user-facing surface |
| `security-architect` | the change crosses an authorisation or trust boundary |
| `devops-planner` | the change alters how this deploys or runs |

Before dispatching any of them, run
`bash .claude/scripts/layout-map.sh --check` and regenerate the map if it says
stale. The architect reads it and has no shell to check it with.

Then `red-team-critic`, **once**. Being re-run signals a rushed plan.

Permission mode: **plan** — documents only, no source edits.

## Required output

- `docs/specs/<slug>/plan.md` — always
- `docs/specs/<slug>/critique.md` — always
- `data.md`, `api.md`, `design.md`, `threat-model.md`, `delivery.md` — from
  whichever specialists ran
- One ADR in `docs/adr/NNNN-<slug>.md` per irreversible decision

## Debate escalation

Run `/debate` **before** approving the plan if this change touches any of:
authentication or authorisation, payments or billing, a destructive migration, a
public API contract, PII handling, rate limiting or abuse controls, or anything
whose rollback is not a single revert.

Two agents disagreeing is also a trigger. Do not average their answers — run the
rubric and let the judge decide.

## Gate

This phase closes when:

1. `plan.md` exists with a module map naming one owning agent per file, a
   `Scope:` line covering exactly that map, and `Execution slices` concrete
   enough to brief one at a time.
2. `critique.md` exists and **every** BLOCKER and MAJOR is either resolved in
   the plan or explicitly accepted with a written reason.
3. Every contract crossing a module boundary is stated precisely enough that
   the two sides could be built in parallel.
4. **You approve it**, by sending `approve plan`. The gate refuses to leave PLAN without it,
   and any later edit to `plan.md` needs a new one.

Two decisions belong to THIS phase, not to the moment code is written,
because both are cheap now and expensive later:

- **Reuse.** If the plan creates a file under a shared surface (components,
  pages, services), state what already exists and why it does not cover this.
  Ask the codebase before writing a fifth near-duplicate of something.
  Reuse means shared *policy*, not shared shape. Two things that merely look
  alike are not a reason to extract a helper; see
  `.claude/rules/architecture.md`.
- **Dependencies.** If the plan adds a package, state what already-present
  capability you checked first. A dependency carries transitive packages, a CVE
  surface, a licence and an upgrade obligation — it is the most expensive kind
  of reuse.

Hold both; they become `--reuse` and `--deps` when the gate is opened.

```bash
bash .claude/scripts/gate.sh test
bash .claude/scripts/gate.sh scope "<the plan's Scope: line, verbatim>"
```

The scope is the module map made enforceable: from here on the gate refuses
any source edit outside it, so the engineers in CREATE cannot drift past the
plan no matter how long the session runs. `test` keeps it; `create` carries it.
If CREATE later shows the plan missed a file, amend `plan.md` first, ask me to
send `approve plan` again, then re-run `gate.sh scope` with the amended line — the change is logged, and
VERIFY checks every logged change against the plan.

Tell me to run `/clear` before starting the test phase.
