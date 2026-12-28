---
description: Runs the VERIFY phase — five read-only auditors dispatched in parallel, each returning severity-ranked findings with evidence. Use after the CREATE gate is approved.
disable-model-invocation: true
allowed-tools: Bash(git status *) Bash(git diff *) Bash(cat .claude/state/gate.json) Bash(bash .claude/scripts/gate.sh *) Bash(bash .claude/scripts/risk.sh) Bash(bash .claude/scripts/risk.sh *)
---

Gate: !`cat .claude/state/gate.json 2>/dev/null || echo '{"phase":"idle"}'`
Diff: !`git diff --stat HEAD 2>/dev/null | tail -20`

## Why this is a fan-out, not a step

Security, performance, accessibility, SEO and correctness are genuinely
independent lenses. A single reviewer anchors on the first class of problem it
finds and stops looking. Five narrow reviewers in parallel cost one dispatch and
find five different things.

## Dispatch

Run these **in parallel from a single dispatch**. All are read-only; none may
fix anything in this turn. This is enforced, not only agreed: gate-check.sh
refuses a source edit while the gate phase is `verify`, the same as it does
for every phase except `create`. A finding worth fixing goes back through
CREATE — see "Where findings go" below — not through a source edit made here.

| Agent | Lens | Skip when |
|---|---|---|
| `code-reviewer` | correctness, contract drift, error handling, duplication | never |
| `security-auditor` | authorisation, IDOR, OWASP, dependencies, secrets | never |
| `qa-runner` | real test execution and browser evidence | no runnable suite |
| `perf-a11y-auditor` | Core Web Vitals, axe, keyboard, breakpoints | no UI change |
| `seo-auditor` | metadata, headings, structured data, crawlability | no public route |

Tell each one which of the others you dispatched. A reviewer that assumes a
skipped lens is covered leaves a gap nobody reports.

Each returns findings ranked BLOCKER / MAJOR / MINOR, each citing `file:line`
or an advisory ID, plus evidence paths.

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

## Required output

`docs/specs/<slug>/verification.md` — the merged, deduplicated, severity-ranked
set of findings, plus browser evidence: screenshots at each breakpoint, console
log, network trace.

Merge and rank; do not paste five reports end to end.

## Gate

This phase closes when:

1. Zero BLOCKERs remain.
2. Every MAJOR and MINOR is triaged — fixed, or accepted with a written reason.
3. Evidence exists for each claim. "Done" is a claim; a passing run, a
   screenshot, or an audit file is evidence.
4. **You approve it**, by sending `approve verify`. The gate refuses to leave VERIFY
   without it, so finish `verification.md` first.

## Where findings go

Findings that become work re-enter at **TEST**, not at CREATE. A bug fix gets a
failing test first — that is the same rule the whole pipeline is built on, and
the verify gate is exactly where people are most tempted to skip it.

Once the new test is red and recorded, reopen source with
`bash .claude/scripts/gate.sh advance create`, fix it, then
`bash .claude/scripts/gate.sh advance verify` again — which re-runs the
recorded red command and re-hashes its files, so this round trip is checked
the same way the first one was. Each trip through shows up in `gate-log.tsv`.

Then close the gate to source:

```bash
bash .claude/scripts/gate.sh advance document
```
