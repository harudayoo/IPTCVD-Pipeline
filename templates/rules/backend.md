---
paths:
  - "{{BACKEND_GLOB}}"
---

# Backend standards

**Size.** 800 lines is the bar for a source file, and it is measured, not
suggested: `bash .claude/scripts/ratchet.sh` runs in CI. It is a ratchet, so a
tree already over the bar is recordable — a baselined file may shrink and may
never grow, and an unlisted file may not cross at all. `--list` shows every
file currently over it, largest first.

Lines are what the ratchet counts, and only lines. Function length, nesting
depth and parameter counts need a real parser per language to measure honestly,
so they stay below as stated standards that review checks by reading. Treating
the ratchet's silence as approval of a 300-line function is reading it
backwards.

Size is a proxy, and the reason it is worth measuring is that nobody refactors a
file they cannot hold in their head, so defects pool where the lines do: on the
codebase this pipeline came from, 28 of 30 react-hooks violations lived in one
1,476-line file.

**Boundaries.** Controllers and route handlers stay thin: validate, delegate,
respond. Business logic lives in the service/domain layer. No queries in
controllers.

**Validation.** Validate at the boundary, once, with an explicit schema.
Never trust a value that crossed a process or network edge.

**Errors.** One error envelope shape for the whole API. Never leak stack
traces, SQL, or internal paths to a client. Log the cause, return a code.

**Transactions.** Any multi-write operation is transactional. State the
isolation assumption in a comment where it matters.

**Data access.** Parameterised queries only. Eager-load relations that a loop
will touch — an N+1 in a request path is a defect, not a nit.

**Logging and tracing.** Structured: one event per line, as key/value pairs,
not interpolated prose. Every request gets a request or correlation ID at the
edge. It goes on every log line for that request, into the response headers,
onto outbound calls, and onto any job the request queues. When the project has
metrics or tracing, a new endpoint or job emits them as well. No PII, tokens,
or secrets in log lines, ever.

**Outbound calls.** Every network call (HTTP, database, cache, queue,
third-party SDK) has an explicit timeout. Never rely on the library default,
which is often "forever". Retry only an idempotent operation, with a ceiling
and exponential backoff plus jitter. A dependency the core flow does not need
(recommendations, analytics, enrichment) fails soft: log it, return the core
result, and don't turn its outage into ours.

**Idempotency.** Anything a client can retry must be safe to retry. A write
that creates or charges something takes an idempotency key, stores the outcome
against it for a stated window, and returns that same outcome on a repeat
instead of acting twice. Webhook and queue consumers deduplicate on the
sender's event ID, because every provider delivers at least once.

**Contracts evolve by expansion.** API responses, request bodies and event or
message payloads change the same way schemas do: add first, migrate readers and
writers, remove last. Old and new clients run side by side during every
deploy, and a mobile client can stay old for months. Removing, renaming or
narrowing a field, or making an optional one required, is a breaking change
even when nothing in this repository reads it. It needs a new version or a
deprecation window that the plan states.

**Async work.** Anything that sends an email/SMS/push notification or does
bulk processing is queued, not run inline in the request cycle — a slow
third-party call in a request handler is a defect, not a nit, once it can be
queued instead.
