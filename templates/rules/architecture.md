---
paths:
  - "{{BACKEND_GLOB}}"
  - "{{FRONTEND_GLOB}}"
---

# Architecture standards

These are proportional. A 40-line script does not need ports and adapters; a
module three teams change does. Where this repository already has a working
convention, follow it. A change does not reorganise code it was not asked to
touch. An exception to any of these goes in the plan with a reason, so review
can judge it.

**Domain logic stays away from I/O.** Business rules don't build SQL, call
HTTP clients, read the clock or the environment, or render markup. They take
plain values and return plain values. I/O lives at the edges and passes those
values in, so you can test a rule without a database and swap a framework
without rewriting it. A rule you can only test through an HTTP request or a
real database is a design finding.

**One reason to change.** A module, class or component has one job. If you
can't name it in one sentence without "and", split it. Depend on the narrowest
thing you use: a function that needs a user's id takes the id, not the
request.

**Depend inward.** Where a dependency is genuinely swappable (payment
provider, mailer, storage, clock), domain code depends on a small interface
the edge implements. Don't add an interface that only one implementation will
ever have.

**Group by capability.** New code goes next to the feature it serves
(`billing/`, `checkout/`) when the repository is organised that way, or can
take a new feature folder without breaking its layout. Things that change
together live together. Don't spread one feature across five technical
folders when one would do.

**Shallow coupling.** Talk to direct collaborators. `order.customer.address.city`
reached from outside the order domain means a missing method on the
collaborator. One domain does not import another domain's internals, models or
private helpers. It uses that domain's public entry point.

**YAGNI.** No plugin system, generic base class, config switch or
multi-tenant hook until there is a second real caller, and preferably a third.
Speculative generality is harder to remove than duplication is to merge.

**DRY with judgment.** Deduplicate *policy*: an auth check, a tax rule, a
validation that has to agree everywhere. Coincidental similarity (two forms
that look alike, two formatters) is not duplication. Copy once or twice before
extracting. A shared helper with a flag per caller is a hasty abstraction:
inline it back.

**Contracts at every boundary.** Validate with a runtime schema wherever data
crosses a process edge: API payloads in *and* out, webhooks, queue and event
messages, files, and environment variables. A static type does not survive
serialisation. Validate the environment once at startup and fail fast on a
missing or malformed value. Don't let the first request discover it.

**Configuration outside code.** Environment-specific values, secrets and
feature flags come from configuration, never a literal or a branch on an
environment name. The same build runs in every environment.

**Reversible by default.** Risky behaviour changes (new flows, payment or auth
paths, replaced integrations) ship behind a flag or a staged rollout where the
project has a mechanism for one. Each flag has an owner and a removal
condition. A flag nobody will remove is permanent dead code with extra steps.
