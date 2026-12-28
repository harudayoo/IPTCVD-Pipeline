#!/usr/bin/env bash
# PreToolUse(Bash) + PostToolUse(Bash): the backstop for whatever bash-gate.sh's
# parser cannot see. bash-gate recognises COMMAND SHAPES -- sed -i, a redirect,
# cp, a package manager add. It will always miss one: a script invoked by
# path, a wrapper this repo has not been taught yet, tomorrow's tool. This hook
# does not try to recognise anything. It snapshots which guarded files are
# dirty before the command runs and which are dirty after, and refuses to let
# a NEW one through, whatever produced it.
#
# Registered TWICE in settings.json, as the SAME script with a different
# trailing argument: `.claude/hooks/bash-audit.sh pre` on PreToolUse(Bash),
# `.claude/hooks/bash-audit.sh post` on PostToolUse(Bash). A build that instead
# identifies the event from the hook payload's `hook_event_name` is also
# handled, so this does not depend on argument passing specifically.
#
# MEASURED, not assumed. The audit's original design compared file mtimes with
# `find <roots> -newer <stamp>`. Against a synthetic 6,000-file source tree on
# Windows/Git Bash -- the platform this hook has to run on, not a Linux CI
# runner -- that took roughly 1.4s, almost all of it `sys` time from MSYS's
# stat() path. `git ls-files`/`git diff --name-only` over the same tree took
# roughly 0.35s. Both would run on EVERY Bash call, not only Edit/Write, so the
# difference compounds here faster than anywhere else in this design. git wins
# outright, not merely as a fallback, so this hook never touches mtime at all:
# no stamp file, and no same-second tie to work around with `touch -d`.
#
# A plain before/after set of DIRTY PATHS is not enough, and the first draft
# of this hook shipped that gap before it was caught here in review: dirty is
# a boolean, and a file that is already dirty from a PRIOR Bash call (the
# model ignored the first BLOCKED message, or simply has not reverted yet)
# stays dirty without changing state, so a SECOND write to it during a later
# call would show identically in both snapshots and never be flagged. The
# `find -newer <stamp>` design this replaced did not have that gap, because it
# re-touched its stamp fresh on every single call; matching that per-call
# precision is the actual bar, not merely "detects an eventual write".
#
# So each snapshot line is `path<TAB>content-hash` via `git hash-object`, not
# just a path. Two files: `git diff --name-only HEAD` (tracked, differs from
# HEAD -- catches a write later `git add`ed within the same call, which `git
# ls-files -m` alone would miss once staged) and `git ls-files -o
# --exclude-standard` (brand new, untracked). `comm -13` between the sorted
# PRE and POST `path<TAB>hash` sets then catches both a newly-dirty path AND a
# CONTENT CHANGE to a path that was already dirty, because the hash moves
# either way. `git hash-object` only runs over the (usually small) set of
# already-dirty/untracked paths, never the whole tree, so this stays cheap
# regardless of repository size.
#
# Residual gap, named rather than hidden: restoring a file to the EXACT bytes
# it had at the start of this call, mid-call, leaves its hash unchanged and is
# invisible here -- a write that erases its own evidence. That shape has no
# legitimate reason to exist and is far more elaborate than any bypass this
# repo has measured; accepted as out of scope, the same call the original
# mtime design made about `touch -r`.
set -uo pipefail
SELF="${BASH_SOURCE[0]}"
HOOKDIR="$(cd "$(dirname "$SELF")" && pwd)"
# shellcheck source=/dev/null
. "$HOOKDIR/_guard.sh"

studio_locate "$SELF"
# Read by studio_log_gate in _guard.sh.
# shellcheck disable=SC2034
STUDIO_LOG_STATE="$STUDIO_STATE"
# git runs in the CODEBASE; the snapshots and the gate live in the HOME. One
# directory unless this is an external install.
cd "$STUDIO_PROJECT" 2>/dev/null || exit 0
studio_guard "$SELF" >/dev/null 2>&1 || exit 0

# --- which event is this? -----------------------------------------------
MODE="${1:-}"
if [ "$MODE" != pre ] && [ "$MODE" != post ]; then
  INPUT_PEEK=$(cat 2>/dev/null || true)
  case "$INPUT_PEEK" in
    *'"hook_event_name"'*'"PreToolUse"'*)  MODE=pre ;;
    *'"hook_event_name"'*'"PostToolUse"'*) MODE=post ;;
    *) exit 0 ;;   # neither argument nor payload says which -- nothing to audit
  esac
fi

# --- roots this hook watches --------------------------------------------
PROTECTED="{{SOURCE_ROOTS_REGEX}}"
# "^(src|app)(/|$)" -> "src|app" -> split into git PATHSPECS, not a regex --
# unlike bash-gate.sh's ROOT_ALT (used only inside grep -E, where the outer
# parens are harmless regex grouping), this one feeds `git diff --/-- <paths>`
# directly, and git has no idea what to do with a literal "(src)" pathspec.
ROOT_ALT="${PROTECTED#^}"; ROOT_ALT="${ROOT_ALT%'(/|$)'}"
ROOT_ALT="${ROOT_ALT#\(}"; ROOT_ALT="${ROOT_ALT%\)}"
[ -n "$ROOT_ALT" ] || exit 0
# A `*` segment compiled to `[^/]+` is `*` to git's pathspec matcher, and an
# ERE escape (`Web\.Api`) is a literal character there too.
ROOT_ALT="${ROOT_ALT//'[^/]+'/*}"
set -f
OLDIFS="$IFS"; IFS='|'; set -- $ROOT_ALT; IFS="$OLDIFS"
set +f
ROOTS="$*"
MANIFESTS="package.json composer.json Cargo.toml go.mod pyproject.toml requirements.txt Gemfile build.gradle build.gradle.kts pom.xml"

STAMP="$STUDIO_STATE/.bash-audit-pre.tsv"

# shellcheck disable=SC2086
snapshot() {
  local f
  { git diff --name-only HEAD -- $ROOTS $MANIFESTS 2>/dev/null
    git ls-files -o --exclude-standard -- $ROOTS $MANIFESTS 2>/dev/null
  } | sort -u | while IFS= read -r f; do
      [ -n "$f" ] && [ -f "$f" ] || continue
      printf '%s\t%s\n' "$f" "$(git hash-object -- "$f" 2>/dev/null)"
    done
}

# --- gate.json itself ----------------------------------------------------
# Every door bash-gate.sh knows is shut on gate.json, but an interpreter writing
# it (`python -c "open('.claude/state/gate.json','w')..."`) is no shape a
# parser sees, and it opens the gate outright. So: keep a copy before the call,
# and afterwards accept a changed gate.json only if gate.sh sealed it or it is
# the committed HEAD version (a checkout, reset or pull). Anything else is put
# back. Only the main checkout's gate is watched -- this hook cd's there.
#
# Residual gap, named: something that also forges the seal or this hook's own
# copies, or commits a forged gate.json within the same call, gets through.
# Both take knowing this scheme and leave a trail -- a commit, or a gate.json
# with no matching gate.sh row in gate-log.tsv -- that a "just set the phase"
# shortcut does not.
GATE="$STUDIO_STATE/gate.json"
GATE_PRE="$STUDIO_STATE/.bash-audit-gate.pre"
GATE_PRE_SUM="$STUDIO_STATE/.bash-audit-gate.sum"

gate_change_is_sanctioned() {
  local now blob
  now=$(studio_gate_sum "$GATE")
  [ "$now" = "$(cat "$GATE_PRE_SUM" 2>/dev/null)" ] && return 0
  [ -f "$STUDIO_GATE_SEAL" ] && [ "$now" = "$(cat "$STUDIO_GATE_SEAL" 2>/dev/null)" ] && return 0
  # The committed-HEAD exemption exists for a checkout or reset, and only means
  # something when gate.json is IN the repository. An external home's is not.
  [ "$STUDIO_EXTERNAL" = 1 ] && return 1
  blob=$(git rev-parse -q --verify "HEAD:.claude/state/gate.json" 2>/dev/null) \
    && [ "$(git hash-object -- "$GATE" 2>/dev/null)" = "$blob" ] && return 0
  return 1
}

audit_gate() {
  [ -f "$GATE_PRE_SUM" ] || return 0   # pre never ran: nothing to compare
  [ -f "$GATE" ] || return 0           # deleted: gate-check.sh already fails closed on that
  gate_change_is_sanctioned && return 0
  if [ -f "$GATE_PRE" ]; then cp "$GATE_PRE" "$GATE"; else rm -f "$GATE"; fi
  echo "BLOCKED: this Bash command rewrote .claude/state/gate.json without going" >&2
  echo "  through gate.sh. It has been put back to what it was before the command." >&2
  echo "  The phase is changed with  $(studio_script_cmd gate.sh) <phase> ...  --" >&2
  echo "  that is where the transition checks live." >&2
  studio_log_gate bash-audit BYPASS - "$GATE" gate-rewritten
  exit 2
}

# --- approvals.tsv --------------------------------------------------------
# No Bash command has any business changing it: prompt-context.sh writes it,
# between commands. So a change across a Bash call is put back, unless it is
# now the committed version (a checkout or pull). An approval typed while a
# long command runs is lost to this; that fails closed, and the message says
# to type it again. Same residual gap as gate.json above, and one more: a
# command left running in the background writes after this has looked.
APPR="$STUDIO_STATE/$STUDIO_APPROVALS"
APPR_PRE="$STUDIO_STATE/.bash-audit-approvals.pre"
APPR_BAD=0
audit_approvals() {
  local blob
  [ -f "$APPR_PRE" ] || return 0
  if [ -f "$APPR" ]; then cmp -s "$APPR" "$APPR_PRE" && return 0
  else [ -s "$APPR_PRE" ] || return 0; fi
  if [ "$STUDIO_EXTERNAL" != 1 ] && [ -f "$APPR" ]; then
    blob=$(git rev-parse -q --verify "HEAD:.claude/state/$STUDIO_APPROVALS" 2>/dev/null) \
      && [ "$(git hash-object -- "$APPR" 2>/dev/null)" = "$blob" ] && return 0
  fi
  if [ -s "$APPR_PRE" ]; then cp "$APPR_PRE" "$APPR"; else rm -f "$APPR"; fi
  echo "BLOCKED: this Bash command changed .claude/state/$STUDIO_APPROVALS. It has been put" >&2
  echo "  back. Only the user can approve, by typing it. If they typed an approval while" >&2
  echo "  this command ran, ask them to send it again." >&2
  studio_log_gate bash-audit BYPASS - "$APPR" approvals-rewritten
  APPR_BAD=1
}

if [ "$MODE" = pre ]; then
  mkdir -p "$STUDIO_STATE" 2>/dev/null || true
  snapshot > "$STAMP" 2>/dev/null || true
  if [ -f "$APPR" ]; then cp "$APPR" "$APPR_PRE"; else : > "$APPR_PRE"; fi 2>/dev/null || true
  if [ -f "$GATE" ]; then
    cp "$GATE" "$GATE_PRE" 2>/dev/null || true
    studio_gate_sum "$GATE" > "$GATE_PRE_SUM" 2>/dev/null || true
  else
    rm -f "$GATE_PRE" 2>/dev/null || true
    printf 'absent\n' > "$GATE_PRE_SUM" 2>/dev/null || true
  fi
  exit 0
fi

audit_approvals
audit_gate
[ "$APPR_BAD" = 0 ] || exit 2

# --- post: only matters once the phase says source should be untouched ---
PHASE=""
if [ -f "$GATE" ]; then
  if command -v jq >/dev/null 2>&1; then
    PHASE=$(jq -r '.phase // ""' "$GATE" 2>/dev/null) || PHASE=""
  fi
  [ -n "$PHASE" ] || PHASE=$(grep -o '"phase"[[:space:]]*:[[:space:]]*"[^"]*"' "$GATE" 2>/dev/null \
    | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//')
fi
[ -n "$PHASE" ] || PHASE="idle"
[ "$PHASE" = "create" ] && exit 0

# No pre-snapshot means the PreToolUse half never ran for this call (a fresh
# install mid-configure, or the pair somehow did not both fire). Nothing to
# compare against -- fail OPEN, the same as every other measurement in this
# hook set. bash-gate.sh is still the pre-emptive door; this is its backstop,
# not the only lock.
[ -f "$STAMP" ] || exit 0

AFTER="$(snapshot)"
BEFORE="$(cat "$STAMP" 2>/dev/null || true)"
# Each line is `path<TAB>hash`; comm on the full line catches BOTH a path new
# to the dirty set and a hash change on a path already in it. The path alone
# (cut -f1) is what gets reported and reverted -- and de-duplicated, in case a
# file's hash somehow appears twice (it cannot, but a report should never
# repeat a filename regardless).
NEW="$(comm -13 <(printf '%s\n' "$BEFORE") <(printf '%s\n' "$AFTER") 2>/dev/null \
       | sed '/^$/d' | cut -f1 | sort -u)"
[ -n "$NEW" ] || exit 0

echo "BLOCKED: this Bash command changed a guarded file, and the gate phase is" >&2
echo "  '$PHASE', not 'create'. No parser recognised the command that did it --" >&2
echo "  bash-gate.sh only catches shapes it knows; this is the backstop for the" >&2
echo "  ones it does not." >&2
printf '%s\n' "$NEW" | sed 's/^/    /' >&2
FILELIST="$(printf '%s' "$NEW" | tr '\n' ' ')"
echo "Revert it:  git checkout -- $FILELIST" >&2
echo "Or open the gate properly:  $(studio_script_cmd gate.sh) create --problem \"...\" --red \"...\"" >&2
while IFS= read -r f; do
  [ -n "$f" ] || continue
  studio_log_gate bash-audit BYPASS "$PHASE" "$f" post-hoc
done <<EOF
$NEW
EOF
exit 2
