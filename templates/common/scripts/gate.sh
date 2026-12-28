#!/usr/bin/env bash
# Reads and writes .claude/state/gate.json -- the plan record the hooks enforce.
#
# The gate began as a boolean ({"phase":"create"}) and certified only that a
# plan EXISTED, never what it said. The two phases with an artifact but nothing
# gate-readable are reliably the two that get skipped -- IDEA, because stating
# the problem feels like overhead once you can already see the fix, and TEST,
# because writing the test after the code still produces a green suite. A test
# written after the implementation is worse than no test: it reads as coverage
# while having never once failed.
#
# So the phases now carry their answer in the same place the phase name does.
#
#   bash .claude/scripts/gate.sh test --red-cmd "npm test -- --filter dues"
#     # runs it, requires it to FAIL with assertion-shaped output, and
#     # records which test file(s) produced the failure plus their content
#     # hash -- not a sentence about a test, the test itself, run.
#
#   bash .claude/scripts/gate.sh create \
#     --problem "National finance summed every chapter's dues into the total" \
#     [--red    "DuesTest::national_excludes_chapter fails: expected 0, got 41250"] \
#     [--reuse  "extend DuesScope; it already models the two tiers"] \
#     [--deps   "no date helper here; hand-rolled the same parser in 3 places"] \
#     [--scope  "src/services/dues.ts,src/http/DuesController.ts,src/dues/*"]
#
#     # when the change fixes a bug, `create` takes the same --found-by, --from
#     # and --missed as `fix` below; outcomes.sh reports them
#
#   bash .claude/scripts/gate.sh scope "src/services/dues.ts,src/dues/*"
#     # replace the file map on record, keeping every note; logged as a SCOPE
#     # row with the old and new map, so a widened scope is visible at VERIFY
#
#   bash .claude/scripts/gate.sh next      # where the slice stands, what is
#                                          # missing, and the exact next command
#   bash .claude/scripts/gate.sh plan --slug dues-export
#     # names the slice; docs/specs/<slug>/ is where `next` looks for artifacts
#
#   bash .claude/scripts/gate.sh fix --problem "..." \
#     --found-by client|production|qa|developer --from <slug>|before|unknown \
#     [--missed plan|test|review|risk-check]
#     # the small-fix lane (/fix): opens source on a RECORDED red test, the
#     # user's approval, and the files already named with `scope`: at most three
#     # exact paths, no globs, no migrations, nothing named like auth, payment
#     # or data-access code. No plan phase. Anything else is refused.
#
#   bash .claude/scripts/gate.sh advance verify   # next phase, SAME notes --
#                                          # also re-runs red_cmd and re-hashes
#                                          # red_files; refuses if either moved
#   bash .claude/scripts/gate.sh advance document [--slug <slug>]
#     # when the diff touches auth, payments, data access and the like (see
#     # risk.sh), refuses until verification.md answers for each area
#   bash .claude/scripts/gate.sh idle      # handoff -- reset, so the default
#                                          # is blocked again
#   bash .claude/scripts/gate.sh show      # what is on record right now
#   bash .claude/scripts/gate.sh log       # the decision history
#   bash .claude/scripts/gate.sh approvals [slug]   # who approved what, when,
#                                          # and whether it has changed since
#
# There is no command that approves. Only the user can, by sending the message
# `approve plan` (or verify, fix, idea, test, create); prompt-context.sh records
# it. A named slice needs its plan approved to leave PLAN and to open source,
# and its verification approved to leave VERIFY. /fix needs its red test and
# file list approved. An edit after approval needs a new one.
#
# Use `advance` for every transition INSIDE a slice. A phase change is not a new
# plan. Writing the phase by hand -- which is what "update gate.json: set phase
# to create" means when read literally -- erases the notes and slams the gate
# shut on a change that had answered everything correctly, one phase after the
# mistake was made.
#
# --reuse is required to CREATE a file under a shared-surface directory.
# --deps is required to edit a dependency manifest.
# --scope, once recorded, refuses source edits outside it. It is the plan's
# file map as comma-separated globs (`*` crosses `/`). Test files and docs are
# never scope-limited. Record it from the plan; amend it only when the PLAN
# changes, never to let an edit through.
#
# --red, if omitted, is filled in from a `test --red-cmd` record when one is on
# file and still describes a real failure. Without a live record, state it by
# hand: either the evidence directly, or an honest "n/a: <reason>" -- a design
# token has no failing test to write. The hook cannot judge testability, so it
# requires the answer to be STATED rather than guessing; the reviewing agent
# checks the answer against the diff. A hand-typed --red is accepted even with
# no record behind it (the n/a escape valve would be pointless otherwise), but
# is logged as `red-manual` rather than `red-recorded` so the rate is visible.
set -uo pipefail

# Resolve this script's own path BEFORE changing directory. usage() reads the
# header back out of $0, and after the cd a relative $0 no longer resolves --
# so `--help` printed a sed error and exited 0, which is a help text that
# reports success while telling you nothing.
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

# The content floors (problem/red/reuse/deps, how long is long enough) live in
# _guard.sh's studio_validate_notes now, not here -- a hand-written gate.json
# used to open the gate on notes this CLI would have refused, because the two
# checks were separate implementations that happened to agree. One function,
# sourced by both.
GUARD_SH="$(dirname "$SELF")/../hooks/_guard.sh"
if [ -f "$GUARD_SH" ]; then
  # shellcheck source=/dev/null
  . "$GUARD_SH"
else
  echo "gate.sh: cannot find _guard.sh at $GUARD_SH -- the content floors live there now." >&2
  exit 1
fi

# State is read and written in the HOME; everything else -- `--red-cmd`, the
# git calls that record which test files produced the red -- runs in the
# PROJECT. The same directory unless this is an external install (see
# studio_locate in _guard.sh).
studio_locate "$SELF"
# Read by studio_log_gate in _guard.sh.
# shellcheck disable=SC2034
STUDIO_LOG_STATE="$STUDIO_STATE"
cd "$STUDIO_PROJECT" || { echo "gate.sh: cannot enter the project at $STUDIO_PROJECT" >&2; exit 1; }
GATE="$STUDIO_STATE/gate.json"

# JSON-escape: backslash and quote, then control characters that would break
# the file. These values arrive from a human sentence, not a machine.
esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\000-\037'; }

# The header IS the help text, so it cannot drift from the implementation.
# The range ends at `set -u`, found rather than hardcoded: a hardcoded line
# number silently truncates the help the first time the header grows.
usage() {
  sed -n "2,$(( $(grep -n '^set -u' "$SELF" | head -1 | cut -d: -f1) - 1 ))p" "$SELF" \
    | sed 's/^# \{0,1\}//'
}

# read_key <name> -- prints the value on record for one gate.json field, or
# nothing. Shared by `advance`, `create`/`verify`'s red_cmd fallback, and
# `test --red-cmd`, so there is one reader for every field this file writes.
read_key() {
  if command -v jq >/dev/null 2>&1; then
    v=$(jq -r --arg k "$1" '.[$k] // ""' "$GATE" 2>/dev/null) && [ -n "$v" ] && { printf '%s' "$v"; return; }
  fi
  grep -o "\"$1\"[[:space:]]*:[[:space:]]*\"\(\\\\.\|[^\"\\\\]\)*\"" "$GATE" 2>/dev/null \
    | head -1 | sed "s/^\"$1\"[[:space:]]*:[[:space:]]*\"//; s/\"$//; s/\\\\\"/\"/g"
}

# read_all_keys -- populates every field this file knows about, from $GATE.
read_all_keys() {
  PROBLEM=$(read_key problem); RED=$(read_key red); SCOPE=$(read_key scope)
  REUSE=$(read_key reuse); DEPS=$(read_key deps)
  RED_CMD=$(read_key red_cmd); RED_RC=$(read_key red_rc); RED_AT=$(read_key red_at)
  RED_FILES=$(read_key red_files); RED_SHA=$(read_key red_sha)
  SLUG=$(read_key slug); LANE=$(read_key lane)
  RISK=$(read_key risk)
}

# write_gate <phase> -- writes every currently-set field (unset ones simply do
# not appear, same as the hand-rolled versions this replaces). One writer, so
# a field added here is a field every caller gets, instead of three call sites
# to keep in sync by hand.
write_gate() {
  {
    printf '{"phase":"%s"' "$1"
    [ -n "${SLUG:-}" ]      && printf ',"slug":"%s"'      "$(esc "$SLUG")"
    [ -n "${BASE:-}" ]      && printf ',"base":"%s"'      "$(esc "$BASE")"
    [ -n "${RISK:-}" ]      && printf ',"risk":"%s"'      "$(esc "$RISK")"
    [ "${ROUNDS:-0}" != 0 ] && printf ',"rounds":"%s"'    "$ROUNDS"
    [ -n "${FOUND_BY:-}" ]  && printf ',"found_by":"%s"'  "$(esc "$FOUND_BY")"
    [ -n "${ORIGIN:-}" ]    && printf ',"origin":"%s"'    "$(esc "$ORIGIN")"
    [ -n "${MISSED:-}" ]    && printf ',"missed":"%s"'    "$(esc "$MISSED")"
    [ -n "${LANE:-}" ]      && printf ',"lane":"%s"'      "$(esc "$LANE")"
    [ -n "${PROBLEM:-}" ]   && printf ',"problem":"%s"'   "$(esc "$PROBLEM")"
    [ -n "${RED:-}" ]       && printf ',"red":"%s"'       "$(esc "$RED")"
    [ -n "${SCOPE:-}" ]     && printf ',"scope":"%s"'     "$(esc "$SCOPE")"
    [ -n "${REUSE:-}" ]     && printf ',"reuse":"%s"'     "$(esc "$REUSE")"
    [ -n "${DEPS:-}" ]      && printf ',"deps":"%s"'      "$(esc "$DEPS")"
    [ -n "${RED_CMD:-}" ]   && printf ',"red_cmd":"%s"'   "$(esc "$RED_CMD")"
    [ -n "${RED_RC:-}" ]    && printf ',"red_rc":"%s"'    "$(esc "$RED_RC")"
    [ -n "${RED_AT:-}" ]    && printf ',"red_at":"%s"'    "$(esc "$RED_AT")"
    [ -n "${RED_FILES:-}" ] && printf ',"red_files":"%s"' "$(esc "$RED_FILES")"
    [ -n "${RED_SHA:-}" ]   && printf ',"red_sha":"%s"'   "$(esc "$RED_SHA")"
    printf ',"updated_at":"%s"' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '}\n'
  } > "$GATE"
  seal_gate
}

# seal_gate -- record the checksum of the gate.json THIS script just wrote, so
# bash-audit.sh can tell it apart from one an interpreter wrote behind the
# parser's back. Best-effort: a missing seal only means the audit falls back
# to comparing against HEAD.
seal_gate() { studio_gate_sum "$GATE" > "$STUDIO_GATE_SEAL" 2>/dev/null || true; }

# log_phase <new> -- one row per transition. This replaces an `approved` list
# the skills asked the agent to append to gate.json by hand: settings deny that
# edit, the next write_gate dropped it, and nothing ever read it. A row says
# the transition was made and when. Who approved it is approvals.tsv.
log_phase() { studio_log_gate gate.sh PHASE "$1" "${SLUG:--}" "from=${PHASE_WAS:-idle}"; }

# lane_fits <scope> -- the small-fix lane's size limit. Checked here and not
# only in the /fix skill, because a lane whose limit is prose is just a way
# round the plan phase.
lane_fits() {
  local n=0 e oldifs="$IFS" why=""
  IFS=','; set -f
  for e in $1; do
    e="${e#"${e%%[![:space:]]*}"}"; e="${e%"${e##*[![:space:]]}"}"; e="${e#./}"
    [ -n "$e" ] || continue
    n=$((n + 1))
    case "$e" in
      *[*?[]*) why="'$e' is a glob; name exact files" ;;
      migrations/*|*/migrations/*|migration/*|*/migration/*|*schema.prisma|*schema.rb)
        why="'$e' is a schema change, which needs a plan" ;;
    esac
    # Judged by NAME, so it is a floor and not a finding: a neutrally named
    # file can still hold an authorisation check, which is what the /fix review
    # is told to look for. `auth` excludes `author` but not `authorise`.
    grep -qiE 'auth([^o]|ori[sz]|$)|login|passw|session|permission|polic(y|ies)|credential|secret|crypt|jwt|tenant|security|payment|billing|checkout|repositor(y|ies)|quer(y|ies)|(^|/)(models?|entities|dao)/' <<<"$e" \
      && why="'$e' looks like security, payment or data-access code"
  done
  set +f; IFS="$oldifs"
  [ "$n" -gt 0 ] || why="no files named"
  [ "$n" -le 3 ] || why="$n files; the limit is 3"
  [ -z "$why" ] && return 0
  echo "refusing: this does not fit the small-fix lane ($why)." >&2
  echo "  Run it through the full pipeline (/feature, or the conductor agent)." >&2
  return 1
}

valid_slug() {
  case "$1" in
    ""|.*|*[!A-Za-z0-9._-]*)
      echo "refusing: --slug takes letters, digits, '.', '_' and '-', as in docs/specs/<slug>/." >&2; return 1 ;;
  esac
}

# find_risk -- sets RISK to the areas this slice's diff touches, comma
# separated. Always recomputed, never trusted from the record: the diff moves.
# A project with no git has no diff to read, which is logged and not blocked.
find_risk() {
  local out rc
  RISK=""
  out=$(bash "$(dirname "$SELF")/risk.sh" --names); rc=$?
  if [ "$rc" = 3 ]; then
    studio_log_gate gate.sh RISK "${PHASE_WAS:-idle}" "${SLUG:--}" not-checked-no-git
    return 0
  fi
  [ "$rc" = 0 ] || { echo "refusing: risk.sh failed, so this diff was not classified." >&2; return 1; }
  RISK=$(printf '%s' "$out" | tr '\n' ',')
}

# unanswered -- prints each area of RISK that verification.md does not settle.
# It can check that an answer was given and cites a line. It cannot check that
# the answer is right; that stays with the reviewer and the person approving.
unanswered() {
  local a line f="$STUDIO_HOME/docs/specs/$SLUG/verification.md" oldifs="$IFS"
  IFS=','
  for a in $RISK; do
    line=""
    [ -n "$SLUG" ] && [ -f "$f" ] \
      && line=$(grep -iE "^[-*[:space:]]*[*\`]*${a}[*\`]*:" "$f" | sed 's/^[^:]*:[*[:space:]]*//')
    if [ -z "$line" ]; then echo "$a: no answer"
    elif grep -qiE '^BLOCKER' <<<"$line"; then echo "$a: open BLOCKER"
    elif grep -qvE '^(PASS[^A-Za-z].*[A-Za-z0-9_)]:[0-9]+.*[A-Za-z]{3}|[Nn]/[Aa].{12,})' <<<"$line"; then
      echo "$a: needs 'PASS <file:line> <why>' or 'n/a: <why>'"
    fi
  done
  IFS="$oldifs"
}

# risk_settled -- the way out of VERIFY.
risk_settled() {
  local open
  find_risk || return 1
  [ -n "$RISK" ] || return 0
  if [ -z "$SLUG" ]; then
    echo "refusing: this diff touches ${RISK//,/, } and the slice has no name, so there" >&2
    echo "  is no verification.md to check. Name it:" >&2
    echo "    $(studio_script_cmd gate.sh) advance document --slug <slug>" >&2
    return 1
  fi
  open=$(unanswered)
  [ -n "$open" ] || return 0
  echo "refusing: docs/specs/$SLUG/verification.md does not answer for every risk area:" >&2
  sed 's/^/  /' <<<"$open" >&2
  echo "  Evidence and questions:  $(studio_script_cmd risk.sh)" >&2
  studio_log_gate gate.sh BLOCK "${PHASE_WAS:-idle}" "$SLUG" "risk-unanswered: $RISK"
  return 1
}

# need_approval <what> -- refuses unless the user approved the artifact as it
# stands now. A slice with no name has no artifact to approve, so it passes
# here; `create` puts that on record.
need_approval() {
  local what="$1" slug="$SLUG" state
  [ "$what" = fix ] && slug=""
  [ "$what" = fix ] || [ -n "$slug" ] || return 0
  state=$(studio_approval_state "$what" "$slug")
  [ "$state" = current ] && return 0
  if [ "$state" = changed ]; then
    echo "refusing: the $what${slug:+ of '$slug'} changed after the user approved it." >&2
  else
    echo "refusing: the user has not approved the $what${slug:+ of '$slug'}." >&2
  fi
  echo "  Show it to them and ask them to send exactly:  approve $what" >&2
  studio_log_gate gate.sh BLOCK "${PHASE_WAS:-idle}" "${slug:--}" "approval-$state: $what"
  return 1
}

# leaving_verify -- every way out of VERIFY that is not `idle`. The plan is
# checked again: one edited after approval is not the plan that was approved.
leaving_verify() {
  risk_settled || return 1
  need_approval verify || return 1
  case "$(studio_approval_state plan "$SLUG")" in changed) need_approval plan || return 1 ;; esac
}

# bug_flag <flag> <value> -- sets one of the three facts a bug fix carries.
# Returns 2 when the flag is not one of them.
bug_flag() {
  case "$1" in
    --found-by) FOUND_BY="$2"
      case "$2" in client|production|qa|developer) return 0 ;; esac
      echo "refusing: --found-by is one of client, production, qa, developer." >&2; return 1 ;;
    --missed) MISSED="$2"
      case "$2" in plan|test|review|risk-check) return 0 ;; esac
      echo "refusing: --missed is one of plan, test, review, risk-check." >&2; return 1 ;;
    --from) ORIGIN="$2"
      case "$2" in before|unknown) return 0 ;; esac
      # A slug nobody has shipped is a typo, and a typo here is a bug counted
      # against work that does not exist.
      if [ -n "$2" ]; then
        valid_slug "$2" || return 1
        [ -d "$STUDIO_HOME/docs/specs/$2" ] && return 0
        awk -F'\t' -v s="$2" '$2 == s { f = 1 } END { exit !f }' "$STUDIO_STATE/outcomes.tsv" 2>/dev/null && return 0
      fi
      echo "refusing: --from '$2' is not a slice on record. Use its docs/specs/<slug>, or" >&2
      echo "  'before' (older than the pipeline), or 'unknown'." >&2
      return 1 ;;
  esac
  return 2
}

# bug_complete -- half an answer would be counted as something it is not.
bug_complete() {
  [ -n "$FOUND_BY" ] && [ -n "$ORIGIN" ] && return 0
  [ -z "$FOUND_BY$ORIGIN$MISSED" ] && [ "$1" != required ] && return 0
  echo "refusing: a bug fix says who found it and what it came from:" >&2
  echo "    --found-by client|production|qa|developer  --from <slug>|before|unknown" >&2
  return 1
}

# record_outcome -- one row per slice that ran to its end. outcomes.sh reads it.
record_outcome() {
  local sha; sha=$(git rev-parse -q --verify HEAD 2>/dev/null) || sha="-"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    "${SLUG:--}" "${LANE:-full}" "${ROUNDS:-0}" "$(r="${RISK%,}"; printf '%s' "${r:--}")" "${FOUND_BY:--}" \
    "${ORIGIN:--}" "${MISSED:-$([ -n "$FOUND_BY" ] && echo unclear || echo -)}" "$sha" "$(printf '%s' "$PROBLEM" | tr '\t\r\n' '   ')" \
    >> "$STUDIO_STATE/outcomes.tsv" 2>/dev/null \
    || echo "warning: could not write outcomes.tsv; this slice is not counted." >&2
}

CMD="${1:-show}"
[ $# -gt 0 ] && shift
PHASE_WAS=""; SLUG=""; LANE=""; BASE=""; RISK=""; ROUNDS=""; FOUND_BY=""; ORIGIN=""; MISSED=""
if [ -f "$GATE" ]; then
  PHASE_WAS=$(read_key phase); SLUG=$(read_key slug); BASE=$(read_key base)
  # These follow the slice through every phase, including the ones that drop
  # its other notes.
  case "$PHASE_WAS" in ""|idle) ;; *)
    ROUNDS=$(read_key rounds); FOUND_BY=$(read_key found_by); ORIGIN=$(read_key origin); MISSED=$(read_key missed) ;;
  esac
fi
# Leaving VERIFY back towards source is review having caught something.
if [ "$PHASE_WAS" = verify ]; then
  case "$CMD ${1:-}" in test*|create*|"advance test"|"advance create") ROUNDS=$(( ${ROUNDS:-0} + 1 )) ;; esac
fi
# The commit the slice started on, set by the first command that opens one.
# Everything committed after it is still part of the slice under review.
case "$PHASE_WAS" in ""|idle) BASE="" ;; esac
[ -n "$BASE" ] || case "$CMD" in
  plan|test|create|verify|advance) BASE=$(git rev-parse -q --verify HEAD 2>/dev/null) || BASE="" ;;
esac

# Out of PLAN by any door that leads towards source.
if [ "$PHASE_WAS" = plan ]; then
  case "$CMD ${1:-}" in
    test*|create*|verify*|"advance test"|"advance create"|"advance verify") need_approval plan || exit 1 ;;
  esac
fi

case "$CMD" in
  approvals)
    LOG="$STUDIO_STATE/$STUDIO_APPROVALS"
    [ -s "$LOG" ] || { echo "no approvals recorded yet"; exit 0; }
    while IFS=$'\t' read -r ts who slice what target hash sha note; do
      [ -z "${1:-}" ] || [ "$1" = "$slice" ] || continue
      now=$(studio_approval_target "$what" "$([ "$slice" = - ] || printf '%s' "$slice")"); st="changed since"
      [ "${now##*$'\t'}" = "$hash" ] && st="unchanged"
      [ "$what" = fix ] && st="at commit $(printf '%.7s' "$sha")"
      printf '%s  %-7s %-20s %s\n    %s (%s)%s\n' "$ts" "$what" "$slice" "$who" "$target" "$st" "${note:+  note: $note}"
    done < "$LOG"
    ;;

  idle|plan|document)
    if [ "$CMD" = plan ] && [ $# -gt 0 ]; then
      [ "$1" = "--slug" ] || { echo "unknown flag: $1" >&2; usage >&2; exit 1; }
      valid_slug "${2:-}" || exit 1
      [ "$2" = "$SLUG" ] || { ROUNDS=""; FOUND_BY=""; ORIGIN=""; MISSED=""; }
      SLUG="$2"
    fi
    if [ "$CMD" = document ]; then leaving_verify || exit 1; PROBLEM=$(read_key problem); fi
    # idle is never refused: unfinished work has to be able to stop. But a
    # risky diff leaving unreviewed is said out loud and put on record.
    if [ "$CMD" = idle ]; then
      case "$PHASE_WAS" in create|verify)
        if find_risk && [ -n "$RISK" ] && [ -n "$(unanswered)" ]; then
          echo "warning: closing with no review answer on: ${RISK//,/, }. Do not ship this diff yet." >&2
          studio_log_gate gate.sh RISK "$PHASE_WAS" "${SLUG:--}" "closed-unreviewed: $RISK"
        fi ;;
      esac
    fi
    mkdir -p "$(dirname "$GATE")"
    log_phase "$CMD"
    if [ "$CMD" = idle ]; then
      LANE=$(read_key lane)
      case "$PHASE_WAS:$LANE" in document:*|verify:fix)
        PROBLEM=$(read_key problem); RISK=$(read_key risk); record_outcome ;;
      esac
    fi
    # idle closes the slice, so it drops its name along with everything else.
    if [ "$CMD" = idle ]; then
      printf '{"phase":"idle"}\n' > "$GATE"
      seal_gate
    else
      write_gate "$CMD"
    fi
    echo "gate: $CMD — source edits are blocked."
    ;;

  next)
    # Read-only. Runs nothing it reports on: in particular it never runs
    # red_cmd, so asking where you are is always cheap.
    GS="$(studio_script_cmd gate.sh)"
    if [ -f "$GATE" ]; then read_all_keys; fi
    PH="${PHASE_WAS:-idle}"
    SD=""; [ -n "$SLUG" ] && SD="$STUDIO_HOME/docs/specs/$SLUG"
    echo "phase: $PH${SLUG:+   slice: $SLUG}${LANE:+   lane: $LANE}"
    # ask <what> -- the user's move, when it is theirs
    ask() { [ -n "$SD" ] && [ "$(studio_approval_state "$1" "$SLUG")" != current ] && echo "waiting for the user to send:  approve $1"; }
    need() { [ -z "$SD" ] || [ -s "$SD/$1" ] || echo "missing: docs/specs/$SLUG/$1"; }
    case "$PH" in
      plan)
        need plan.md; need critique.md
        [ -n "$SD" ] || echo "note: no slug on record -- $GS plan --slug <slug> lets this check the artifacts."
        if [ -n "$SD" ] && ! ask plan; then echo "next: $GS test"
        else echo "next: once the plan is approved:  $GS test"; fi ;;
      test)
        PSCOPE=""
        [ -n "$SD" ] && [ -f "$SD/plan.md" ] \
          && PSCOPE=$(sed -n 's/^[-*[:space:]]*Scope:[*[:space:]]*//p' "$SD/plan.md" | head -1 | tr -d '`"')
        if [ -z "$SCOPE" ] && [ -n "$SD" ]; then
          echo "missing: the plan's file map"
          echo "next: $GS scope \"${PSCOPE:-<the Scope: line from plan.md>}\""
        elif [ -z "$RED_CMD" ] || [ "${RED_RC:-0}" = 0 ]; then
          echo "missing: a recorded failing test"
          echo "next: $GS test --red-cmd \"<the failing test command>\""
        elif [ -n "$SD" ]; then
          echo "next: once approved:  $GS create --problem \"<what breaks, and what is out of scope>\""
        else
          echo "next: once approved:  $GS create --problem \"<what breaks, and what is out of scope>\""
          echo "  or, for a small fix:"
          [ -n "$SCOPE" ] || echo "    $GS scope \"<up to 3 exact files>\""
          [ "$(studio_approval_state fix "")" = current ] || echo "    then the user sends:  approve fix"
          echo "    $GS fix --problem \"<what breaks>\" --found-by <who> --from <slug|before|unknown>"
        fi ;;
      create)
        [ "$LANE" = fix ] || need evidence/tests-green.txt
        [ -n "$RED_CMD" ] && echo "turn green: $RED_CMD"
        echo "next: once it is green:  $GS advance verify" ;;
      verify)
        if [ "$LANE" = fix ]; then
          echo "next: one review, no BLOCKER left, then:  $GS idle"
        else
          need verification.md
          if find_risk 2>/dev/null && [ -n "$RISK" ]; then
            echo "risk: ${RISK//,/, }   (evidence and questions: $(studio_script_cmd risk.sh))"
            unanswered | sed 's/^/missing: risk answer, /'
          fi
          ask verify && echo "next: once approved with zero BLOCKERs:  $GS advance document" \
            || echo "next: with zero BLOCKERs:  $GS advance document"
        fi
        echo "  findings to fix:  $GS advance create" ;;
      document)
        echo "next: docs updated, then:  $GS idle   (and /handoff)" ;;
      *)
        echo "next: no slice is open. Small bug with a test: /fix. Anything with a design question: start a slice with $GS plan --slug <slug>" ;;
    esac
    ;;

  fix)
    if [ -f "$GATE" ]; then read_all_keys; else RED_CMD=""; RED_RC=""; fi
    PROBLEM=""; REUSE=""; DEPS=""; WANT=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --problem) shift; PROBLEM="${1:-}" ;;
        --scope)   shift; WANT="${1:-}" ;;
        --found-by|--from|--missed) bug_flag "$1" "${2:-}" || exit 1; shift ;;
        *) echo "unknown flag: $1 (the fix lane takes --problem, --scope, --found-by, --from, --missed)" >&2; exit 1 ;;
      esac
      [ $# -gt 0 ] && shift
    done
    # The recorded red is what this lane trades the plan phase for, so unlike
    # `create` there is no typed-sentence or n/a way in.
    if [ "$PHASE_WAS" != test ] || [ -z "$RED_CMD" ] || [ "${RED_RC:-0}" = 0 ]; then
      echo "refusing: the fix lane opens only on a recorded failing test. First:" >&2
      echo "    $(studio_script_cmd gate.sh) test --red-cmd \"<the failing test command>\"" >&2
      exit 1
    fi
    lane_fits "${WANT:-${SCOPE:-}}" || exit 1
    if [ -z "$SCOPE" ] || [ "${WANT:-$SCOPE}" != "$SCOPE" ]; then
      echo "refusing: record the files before asking for approval, so it covers them:" >&2
      echo "    $(studio_script_cmd gate.sh) scope \"${WANT:-<up to 3 exact files>}\"" >&2
      exit 1
    fi
    bug_complete required || exit 1
    need_approval fix || exit 1
    RED="recorded: \`$RED_CMD\` exited $RED_RC ($RED_AT)"
    studio_validate_notes "$PROBLEM" "$RED" "" "" || exit 1
    LANE=fix
    write_gate create
    echo "gate: create (small-fix lane) — source open for: $SCOPE"
    studio_log_gate gate.sh OPEN create lane:fix red-recorded
    ;;

  test)
    if [ "${1:-}" = "--red-cmd" ]; then
      # --- record red evidence, not a sentence about it -------------------
      #
      # {"phase":"create","red":"n/a"} used to open the gate on a CLAIM. A
      # freely-typed --red was never checked against anything, so "the test
      # fails" and an actual failing test carried identical weight. This
      # requires the SECOND one: run the command, require it to fail, require
      # the failure to read like a test failure rather than a crash, and
      # record which test file(s) produced it and their content hash -- so
      # gate-check.sh can freeze them during CREATE and `advance verify` can
      # catch a red test quietly weakened until it passed.
      RED_CMD_ARG=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --red-cmd) shift; RED_CMD_ARG="${1:-}" ;;
          -h|--help) usage; exit 0 ;;
          *) echo "unknown flag: $1" >&2; usage >&2; exit 1 ;;
        esac
        shift
      done
      [ -n "$RED_CMD_ARG" ] || { echo "refusing: --red-cmd needs a command to run." >&2; exit 1; }

      RCOUT=$(eval "$RED_CMD_ARG" 2>&1); RCRC=$?
      if [ "$RCRC" -eq 0 ]; then
        echo "refusing: --red-cmd exited 0. A red test FAILS before the code exists" >&2
        echo "  -- this command did not." >&2
        exit 1
      fi
      if ! grep -qE "$STUDIO_ASSERTION_PATTERN" <<<"$RCOUT"; then
        echo "refusing: --red-cmd exited $RCRC, but nothing in its output reads as a" >&2
        echo "  test failure (no FAIL/ERROR/assert-style line). A crash or a syntax" >&2
        echo "  error in the command is not evidence the test you meant to write" >&2
        echo "  actually failed." >&2
        exit 1
      fi

      # red_files: TEST files changed vs HEAD, or untracked, narrowed to the
      # SAME filename shapes gate-check.sh already trusts as tests -- declared
      # there once; matched here by the identical basename patterns so a file
      # this records as evidence is exactly one gate-check.sh would freeze.
      RFILES=""
      while IFS= read -r rf; do
        [ -n "$rf" ] || continue
        case "${rf##*/}" in
          *.test.*|*.spec.*|*_test.*|test_*|*Test.php|*Spec.php|*.Tests.cs|*Tests.cs|*Test.cs|conftest.py{{EXTRA_TEST_PATTERNS}})
            RFILES="$RFILES
$rf" ;;
        esac
      done < <({ git diff --name-only HEAD 2>/dev/null; git ls-files -o --exclude-standard 2>/dev/null; } | sort -u)
      RFILES=$(printf '%s\n' "$RFILES" | sed '/^$/d' | sort -u)

      if [ -z "$RFILES" ]; then
        echo "refusing: --red-cmd failed correctly, but no test file is changed or" >&2
        echo "  untracked. Nothing here can be frozen during create or re-checked at" >&2
        echo "  verify -- write the failing test first, then record it." >&2
        exit 1
      fi

      RSHA=""
      while IFS= read -r rf; do
        [ -n "$rf" ] || continue
        [ -f "$rf" ] || continue
        RSHA="$RSHA
$rf:$(git hash-object -- "$rf" 2>/dev/null)"
      done <<EOF
$RFILES
EOF
      RSHA=$(printf '%s\n' "$RSHA" | sed '/^$/d')

      if [ -f "$GATE" ]; then read_all_keys; else
        PROBLEM=""; RED=""; SCOPE=""; REUSE=""; DEPS=""
      fi
      LANE=""
      RED_CMD="$RED_CMD_ARG"; RED_RC="$RCRC"
      RED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
      RED_FILES="$(printf '%s' "$RFILES" | tr '\n' ',')"
      RED_SHA="$(printf '%s' "$RSHA" | tr '\n' ',')"

      mkdir -p "$(dirname "$GATE")"
      write_gate test
      NFILES=$(printf '%s\n' "$RFILES" | grep -c .)
      echo "gate: red recorded (exit $RCRC, $NFILES test file(s)):"
      printf '%s\n' "$RFILES" | sed 's/^/  /'
      studio_log_gate gate.sh RED test "$RED_CMD_ARG" "rc=$RCRC files=$NFILES"
    else
      # The slice's name and the file map recorded at the end of PLAN survive
      # into TEST; nothing else does.
      KEEP_SCOPE=""
      [ -f "$GATE" ] && KEEP_SCOPE=$(read_key scope)
      mkdir -p "$(dirname "$GATE")"
      SCOPE="$KEEP_SCOPE"
      write_gate test
      log_phase test
      echo "gate: test — source edits are blocked."
    fi
    ;;

  show)
    if [ -f "$GATE" ]; then
      cat "$GATE"
      # A gate open for source with no file map is legal -- a gate from before
      # scope existed must keep working -- but it is the drift the map exists
      # to stop, so say so where someone is already looking.
      case "$(read_key phase)" in
        create|verify)
          [ -n "$(read_key scope)" ] || echo "note: no scope on record -- source edits are not limited to the plan's file map." ;;
      esac
    else
      echo "no $GATE (treated as idle)"
    fi
    ;;

  scope)
    # Replace the file map on record WITHOUT touching the notes or the phase.
    #
    # Allowed in any phase, because the plan can legitimately change mid-slice
    # and forcing a round trip through `plan` would only teach people to skip
    # the scope entirely. The guard is visibility instead: every change is a
    # SCOPE row in gate-log.tsv carrying the old and the new map, and the
    # VERIFY reviewers read that log. A scope widened to let one edit through
    # is a finding there, not a silent detour.
    NEWSCOPE="${1:-}"
    case "$NEWSCOPE" in
      -h|--help) usage; exit 0 ;;
      "") echo 'usage: gate.sh scope "<glob>,<glob>,..."   (the plan'"'"'s file map)' >&2; exit 1 ;;
    esac
    if [ ! -f "$GATE" ]; then
      echo "refusing: no $GATE to record a scope on. Open the slice first." >&2
      exit 1
    fi
    PHASE_NOW=$(read_key phase); [ -n "$PHASE_NOW" ] || PHASE_NOW=idle
    read_all_keys
    # The file map is part of the plan. Widening it means amending the plan,
    # and an amended plan is one the user has not approved yet.
    case "$PHASE_NOW" in test|create) need_approval plan || exit 1 ;; esac
    OLDSCOPE="$SCOPE"
    SCOPE="$NEWSCOPE"
    if [ "$LANE" = fix ]; then lane_fits "$SCOPE" || exit 1; fi
    write_gate "$PHASE_NOW"
    echo "gate: scope recorded ($PHASE_NOW): $SCOPE"
    studio_log_gate gate.sh SCOPE "$PHASE_NOW" "$SCOPE" "was: ${OLDSCOPE:-none}"
    ;;

  advance)
    # Move to the next phase WITHOUT restating the notes.
    #
    # The phase skills hand off between themselves several times per slice
    # (test -> create -> verify), and every one of those transitions used to be
    # "write phase=X into gate.json". Against a gate that also wants `problem`
    # and `red`, that silently erases them -- so the CREATE phase would open the
    # gate and the very next transition would slam it shut on a slice that had
    # answered everything correctly. A phase change is not a new plan; it should
    # carry the plan it already has.
    NEXT="${1:-}"
    case "$NEXT" in
      idle|plan|test|create|verify|document) ;;
      *) echo "usage: gate.sh advance <plan|test|create|verify|document|idle> [--slug <slug>]" >&2; exit 1 ;;
    esac
    # Closing is closing, however it is spelled: one path, one warning.
    [ "$NEXT" = idle ] && exec bash "$SELF" idle
    NEWSLUG=""
    if [ $# -gt 1 ]; then
      [ "$2" = "--slug" ] || { echo "unknown flag: $2" >&2; exit 1; }
      valid_slug "${3:-}" || exit 1
      NEWSLUG="$3"
    fi
    if [ ! -f "$GATE" ]; then
      echo "refusing: no $GATE to advance. Open the slice with: gate.sh create --problem ... --red ..." >&2
      exit 1
    fi

    read_all_keys
    # Kept even if the move is refused below: the user can only approve the
    # artifacts of a slice that has a name.
    if [ -n "$NEWSLUG" ]; then SLUG="$NEWSLUG"; write_gate "${PHASE_WAS:-idle}"; fi

    # Advancing INTO a source-writing phase still requires the answers, and
    # requires them to clear the same floor `create`/`verify` enforce below --
    # a hand-written gate.json is one `advance` away from carrying "x" as its
    # problem note forever, since advance only ever CARRIES notes forward, it
    # never used to check them.
    case "$NEXT" in
      create|verify)
        if [ -z "$PROBLEM" ] || [ -z "$RED" ]; then
          echo "refusing to advance to '$NEXT': the slice on record carries no problem/red note." >&2
          echo "  Open it properly instead:" >&2
          echo "    $(studio_script_cmd gate.sh) $NEXT --problem \"<what breaks>\" --red \"<the failing test, or n/a: why>\"" >&2
          exit 1
        fi
        if ! studio_validate_notes "$PROBLEM" "$RED" "$REUSE" "$DEPS"; then
          echo "refusing to advance to '$NEXT': the note above is on record but does not answer." >&2
          exit 1
        fi
        ;;
    esac

    # Advancing INTO verify RE-RUNS the recorded red command and requires it
    # to pass now, and re-hashes every red_files entry against the sha
    # recorded when it was captured. Freezing those files during CREATE
    # (gate-check.sh) stops a direct edit; this is the other half -- without
    # it, a red test could still be weakened by any WRITE gate-check.sh
    # cannot see edit-by-edit, or simply left unrun, and `advance verify`
    # would take the agent's word that CREATE worked. A record with no
    # red_cmd (an `n/a: <reason>` slice, or an old gate.json from before this
    # existed) has nothing to re-run and is waved through unchanged.
    if [ "$NEXT" = "verify" ] && [ -n "${RED_CMD:-}" ]; then
      eval "$RED_CMD" >/dev/null 2>&1; VRC=$?
      if [ "$VRC" -ne 0 ]; then
        echo "refusing to advance to verify: the recorded red command still fails" >&2
        echo "  (exit $VRC). CREATE exists to turn it green before VERIFY begins." >&2
        echo "  command: $RED_CMD" >&2
        exit 1
      fi
      if [ -n "${RED_SHA:-}" ]; then
        CHANGED=""
        OLDIFS="$IFS"; IFS=','
        for pair in $RED_SHA; do
          [ -n "$pair" ] || continue
          rf="${pair%%:*}"; wanthash="${pair#*:}"
          if [ ! -f "$rf" ]; then CHANGED="$CHANGED $rf(missing)"; continue; fi
          gothash=$(git hash-object -- "$rf" 2>/dev/null)
          [ "$gothash" = "$wanthash" ] || CHANGED="$CHANGED $rf"
        done
        IFS="$OLDIFS"
        if [ -n "$CHANGED" ]; then
          echo "refusing to advance to verify: the red test file(s) changed since they" >&2
          echo "  were recorded as red evidence -- exactly what freezing them during" >&2
          echo "  CREATE exists to prevent:" >&2
          echo " $CHANGED" >&2
          exit 1
        fi
      fi
      # The re-run just proved this passes now; recording the ORIGINAL
      # failing rc from the TEST phase would make the audit trail claim the
      # test is still red at the moment verify was allowed to start.
      RED_RC="0"
    fi

    case "$NEXT" in
      verify)
        # A file added to an open fix lane was not in what the user approved.
        if [ "$LANE" = fix ]; then need_approval fix || exit 1; fi
        find_risk || exit 1
        if [ -n "$RISK" ] && [ "$LANE" = fix ]; then
          echo "refusing: this fix touches ${RISK//,/, }, which the small-fix lane does not cover." >&2
          echo "  See where:  $(studio_script_cmd risk.sh)" >&2
          echo "  Take it through the full pipeline (/feature, or the conductor agent). The" >&2
          echo "  diff and its test can stay; start with:  $(studio_script_cmd gate.sh) plan --slug <slug>" >&2
          studio_log_gate gate.sh BLOCK create lane:fix "risk: $RISK"
          exit 1
        fi ;;
      document) leaving_verify || exit 1 ;;
    esac

    log_phase "$NEXT"
    write_gate "$NEXT"
    echo "gate: $NEXT (notes carried forward)"
    if [ "$NEXT" = verify ] && [ -n "$RISK" ]; then
      echo "risk: this diff touches ${RISK//,/, }. Each needs an answer in verification.md."
      echo "  Evidence and questions:  $(studio_script_cmd risk.sh)"
      studio_log_gate gate.sh RISK verify "${SLUG:--}" "$RISK"
    fi
    ;;

  log)
    LOG="$STUDIO_STATE/gate-log.tsv"
    if [ ! -f "$LOG" ]; then echo "no decisions recorded yet"; exit 0; fi
    printf '%-22s %-11s %-6s %-8s %s\n' WHEN HOOK VERDICT PHASE TARGET
    tail -"${1:-40}" "$LOG" | while IFS=$'\t' read -r ts hook verdict phase target reason; do
      printf '%-22s %-11s %-6s %-8s %s %s\n' "$ts" "$hook" "$verdict" "$phase" "$target" "${reason:+($reason)}"
    done
    echo
    echo "blocks: $(grep -c 'BLOCK' "$LOG" 2>/dev/null || echo 0)   allows: $(grep -c 'ALLOW' "$LOG" 2>/dev/null || echo 0)"
    ;;

  create|verify)
    PROBLEM=""; RED=""; SCOPE=""; REUSE=""; DEPS=""
    RED_GIVEN=0
    # Carry forward any red_cmd record BEFORE parsing flags, so `--red`
    # omitted below can fall back to it, and so a record from an earlier
    # `test --red-cmd` run is never silently dropped by opening the gate.
    if [ -f "$GATE" ]; then
      RED_CMD=$(read_key red_cmd); RED_RC=$(read_key red_rc)
      RED_AT=$(read_key red_at); RED_FILES=$(read_key red_files); RED_SHA=$(read_key red_sha)
      # The file map is recorded at PLAN time, usually before the gate opens;
      # re-opening without --scope must not quietly drop it.
      SCOPE=$(read_key scope)
    else
      RED_CMD=""; RED_RC=""; RED_AT=""; RED_FILES=""; RED_SHA=""
    fi
    while [ $# -gt 0 ]; do
      case "$1" in
        --problem) shift; PROBLEM="${1:-}" ;;
        --red)     shift; RED="${1:-}"; RED_GIVEN=1 ;;
        --scope)   shift; SCOPE="${1:-}" ;;
        --reuse)   shift; REUSE="${1:-}" ;;
        --deps)    shift; DEPS="${1:-}" ;;
        --found-by|--from|--missed) bug_flag "$1" "${2:-}" || exit 1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown flag: $1" >&2; usage >&2; exit 1 ;;
      esac
      shift
    done

    # --red left unstated falls back to a `test --red-cmd` record, if one is
    # on file and still describes an ACTUAL failure (red_rc non-zero -- a
    # record `advance verify` already re-ran successfully reads red_rc=0 and
    # is stale for opening a NEW gate on). Without a live record, --red must
    # be stated by hand: a free-text CLAIM of a failing test with nothing
    # behind it is exactly what this whole slice exists to stop accepting.
    if [ "$RED_GIVEN" = 0 ] && [ -n "$RED_CMD" ] && [ -n "$RED_RC" ] && [ "$RED_RC" != "0" ]; then
      RED="recorded: \`$RED_CMD\` exited $RED_RC ($RED_AT)"
    fi

    MISSING=""
    [ -z "$PROBLEM" ] && MISSING="--problem"
    [ -z "$RED" ] && MISSING="${MISSING:+$MISSING and }--red"
    if [ -n "$MISSING" ]; then
      echo "refusing to open the gate: $MISSING missing." >&2
      echo "  --problem is the IDEA phase; --red is the TEST phase. Both are one sentence." >&2
      echo "  Record real evidence first, and this fills itself in:" >&2
      echo "    $(studio_script_cmd gate.sh) test --red-cmd \"<the failing test command>\"" >&2
      echo "  No failing test to point at? Say so by hand: --red \"n/a: <why>\"" >&2
      exit 1
    fi

    # Both must carry an ANSWER, not a keystroke. A hook can only check that
    # something was stated; studio_validate_notes checks a SENTENCE was
    # stated -- the same function gate-check.sh calls, so a hand-written
    # gate.json can no longer clear a floor this CLI would have refused.
    if ! studio_validate_notes "$PROBLEM" "$RED" "$REUSE" "$DEPS"; then
      exit 1
    fi

    bug_complete optional || exit 1
    need_approval plan || exit 1
    mkdir -p "$(dirname "$GATE")"
    write_gate "$CMD"
    echo "gate: $CMD — source edits unblocked. Reset at handoff: $(studio_script_cmd gate.sh) idle"

    # Which KIND of --red this is, logged once per open/re-open: a real
    # `test --red-cmd` record, an honest "n/a: <reason>", or a free-text
    # sentence typed by hand with nothing behind it. /studio-report reads
    # gate-log.tsv already for the compliance section; without this row the
    # n/a-versus-recorded rate is invisible there, which is the same "a
    # standard nothing measures is a preference" gap this whole slice exists
    # to close, one level up -- for the --red answer itself, not just for
    # whether one was stated.
    case "$RED_GIVEN:$(printf '%s' "$RED" | cut -c1-3 | tr '[:upper:]' '[:lower:]')" in
      0:*)   RED_KIND=red-recorded ;;
      1:n/a) RED_KIND=red-na ;;
      *)     RED_KIND=red-manual ;;
    esac
    studio_log_gate gate.sh OPEN "$CMD" - "$RED_KIND"
    # Opening with no slice named is the documented path for a trivial change.
    # It has no plan and so no approval, which an audit should be able to see.
    [ -n "$SLUG" ] || studio_log_gate gate.sh OPEN "$CMD" no-slice no-plan-approval
    ;;

  -h|--help) usage ;;
  *) echo "unknown command: $CMD" >&2; usage >&2; exit 1 ;;
esac
