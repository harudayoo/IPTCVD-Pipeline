#!/usr/bin/env bash
# PreToolUse(Edit|Write): blocks source edits unless the pipeline has reached
# the 'create' phase AND the plan on record says what it is for.
#
# Fails CLOSED for the configured source roots (no gate file, unreadable gate
# file, unconfigured hook, or the wrong phase all block). Fails OPEN for
# everything outside them, and for docs/tests/.claude/*.md regardless of phase,
# so writing the plan itself is never blocked by the gate meant to require it.
#
# SIX gates, in the order they fire:
#
#   0. FROZEN      -- a test file named in a recorded `red_files` list cannot
#                     be edited during 'create'. Checked ahead of the
#                     test-file allow rules below, which would otherwise let
#                     a red test be weakened until it passes unnoticed.
#   1. PHASE       -- a plan has been approved and the pipeline is in 'create'.
#   2. CONTENT     -- that plan carries a `problem` and a `red` note. A boolean
#                     gate certifies only that a plan EXISTS, never what it said,
#                     and the two stages with an artifact but nothing
#                     gate-readable are reliably the two that get skipped.
#   3. NEW SURFACE -- creating a file under a shared-surface directory also
#                     needs `reuse`: reuse X / extend X / new because X cannot Y.
#                     "Reuse what is already here" is prose until something asks.
#   4. DEPENDENCY  -- editing a dependency manifest needs `deps`: what
#                     already-present capability was checked first, and why it
#                     does not cover this. A dependency is the most expensive
#                     kind of reuse -- transitive packages, a CVE surface, a
#                     licence, an upgrade obligation -- so it must be a stated
#                     decision, not a reflex.
#   5. SCOPE       -- when the plan recorded a `scope` (the file map, as a
#                     comma-separated glob list), a guarded source file outside
#                     it is refused. "No change outside the plan's file map"
#                     was a sentence in every implementer's prompt and nothing
#                     else; the cheaper model executing a plan drifts past a
#                     sentence long before it drifts past a hook.
#
# The hook cannot judge whether a change is testable, so it does not try: it
# requires the answer to be STATED. "n/a: <reason>" is a legitimate `red` for a
# change with no behaviour to pin. The reviewing agent checks the stated answer
# against the shipped diff.
set -uo pipefail
SELF="${BASH_SOURCE[0]}"
# shellcheck source=/dev/null
. "$(dirname "$SELF")/_guard.sh"
studio_locate "$SELF"

INPUT=$(cat)
FILE="$(json_field "$INPUT" 'tool_input.file_path')"
[ -z "$FILE" ] && exit 0

# --- normalise BEFORE authorising ------------------------------------------
# Pure path logic, no configuration needed, so it runs before everything.
if ! studio_normalise_path FILE; then
  echo 'BLOCKED: path traverses a symlink and neither realpath nor readlink can' >&2
  echo '  resolve it. The unresolved path may name an allow rule while the write' >&2
  echo '  lands somewhere guarded. Refusing to guess.' >&2
  exit 2
fi

PROTECTED="{{SOURCE_ROOTS_REGEX}}"
# Test roots, compiled by configure.sh to ONE anchored ERE (tests, plus
# packages/<one dir>/tests, say). A LIST, because a monorepo has one per
# package; matched with bash's own =~, so no extra process on the Edit/Write
# latency path. Never write an example of the compiled form in a comment
# here: verify.sh reads the first such pattern in this file as the root list.
TEST_ROOTS_RE="{{TEST_ROOTS_REGEX}}"
SHARED_SURFACE="{{SHARED_SURFACE_REGEX}}"

# $STUDIO_ROOT is set by studio_normalise_path above (via studio_find_root):
# the directory of the nearest ancestor carrying its OWN gate.json, which for
# a file inside .worktrees/feat/ is that worktree, not the main checkout. A
# worktree's gate is judged by ITS OWN phase for exactly this reason -- an
# edit inside one must never be silently governed by whatever phase the outer
# checkout happens to be in. Falls back to the plain relative path (resolved
# by the shell against $PWD, same as before this existed) when no gate.json
# was found anywhere up the tree.
#
# EXTERNAL layout: the codebase has no gate.json of its own, so the walk finds
# nothing (or stops at a linked worktree's boundary) and the home's gate
# governs -- one pipeline home per codebase, worktrees included. The walk DOES
# find the home's own gate.json for a file inside the home, which strips that
# file to `.claude/...`/`docs/...` relative to the home -- exactly the shape
# the enforcement-file and allow rules below already judge.
# STUDIO_LOG_STATE is read by studio_log_gate in _guard.sh.
# shellcheck disable=SC2034
if [ -n "$STUDIO_ROOT" ] && { [ "$STUDIO_EXTERNAL" = 0 ] || [ -f "$STUDIO_ROOT/.claude/state/gate.json" ]; }; then
  GATE="$STUDIO_ROOT/.claude/state/gate.json"
  STUDIO_LOG_STATE="$STUDIO_ROOT/.claude/state"
else
  GATE="$STUDIO_STATE/gate.json"
  STUDIO_LOG_STATE="$STUDIO_STATE"
fi

# Dependency manifests are guarded too. Ecosystem-independent, and matched
# EXACTLY at the repo root so a downloaded package's own manifest under a
# vendored tree can never reach this.
MANIFEST=0
case "$FILE" in
  package.json|composer.json|Cargo.toml|go.mod|pyproject.toml|requirements.txt|Gemfile|build.gradle|build.gradle.kts|pom.xml)
    MANIFEST=1 ;;
esac

# Vendored trees are downloaded artifacts, not this project's source. Checked
# before the allow rules so a vendored path can never be read as anything else.
case "$FILE" in
  node_modules/*|*/node_modules/*|vendor/*|*/vendor/*|.git/*|*/.git/*) exit 0 ;;
esac

# --- the enforcement layer itself -------------------------------------------
# Checked BEFORE the ".claude/* is always writable" rule two blocks down, and
# that ordering IS the fix: the blanket allow below exists so a session can
# repair a broken install, but it also means the cheapest bypass of this whole
# pipeline was never a parser gap -- it was `echo 'exit 0' >> .claude/hooks/
# gate-check.sh`, which the old rule waved through unconditionally, gate phase
# and all. hook-integrity.sh catches a change like that in CI, after the fact;
# this stops it from landing at all.
#
# Exit 2 regardless of PHASE -- there is no phase in which a session should be
# able to rewrite the thing that checks phases. What stays OUT of this list
# matters as much as what is in it: .claude/agents, .claude/skills,
# .claude/rules and .claude/agent-memory are deliberately left to the blanket
# allow below, because disarming the pipeline requires touching an enforcement
# FILE, not a prompt or a memory note, and locking those too would make a
# session unable to fix its own agent memory or accumulate the project-memory
# tier the rest of this design depends on.
#
# Case-INSENSITIVE, same reasoning as the guarded-root match below: `.CLAUDE/
# Hooks/x.sh` is `.claude/hooks/x.sh` on Windows and macOS, and a check that
# only matched the lowercase spelling would be exactly as decorative as the
# root match was before it gained -i.
#
# Repair path, checked and found clear rather than assumed: configure.sh,
# install.sh and `hook-integrity.sh --update` all run as ONE Bash tool call --
# `bash configure.sh`, `bash install.sh --plan pro ...`, `bash .claude/scripts/
# hook-integrity.sh --update` -- and bash-gate.sh extracts write targets from
# the COMMAND LINE, never from what a script does once it is already running.
# `bash` is not a program bash-gate parses targets out of, so none of these
# three ever produces a target this case would see, protected or not. The
# same is true of gate.sh itself, which is how it keeps writing gate.json
# after this case starts refusing to.
#
# GATED ON `studio_guard`, i.e. on this file itself having no unresolved
# template placeholder left in it. An unconfigured install's repair path is a
# direct Edit of .claude/settings.json and the hook files -- configure.sh has
# not run yet to regenerate them any other way -- so protecting this set
# before there is a working gate behind it to protect would make a
# half-finished install permanently unrepairable. Once configured, the second
# `studio_guard` check further down (the one that BLOCKS on failure) can never
# fire for these paths anyway, since this block will have already exited.
if studio_guard "$SELF" >/dev/null 2>&1; then
  case "${FILE,,}" in
    .claude/hooks/*|.claude/scripts/*|.claude/state/gate.json|.claude/state/gate.seal|.claude/state/approvals.tsv|.claude/state/outcomes.tsv|.claude/state/.bash-audit-*|.claude/state/hooks.sha256|.claude/state/gate-log.tsv|.claude/settings.json|.claude/settings.local.json|.claude/project-dir|iptcvd-claude|iptcvd-claude.ps1|iptcvd-claude.cmd)
      echo "BLOCKED: $FILE is part of the enforcement layer and cannot be edited" >&2
      echo "  from inside a session, in any gate phase. This is not what the gate is" >&2
      echo "  for -- it is what checks the gate." >&2
      echo "  To change it on purpose: edit it outside this session (or with hooks" >&2
      echo "  disabled), then run  $(studio_script_cmd hook-integrity.sh) --update" >&2
      echo "  and commit the manifest change in the same commit as the edit." >&2
      studio_log_gate gate-check BLOCK - "$FILE" protected-enforcement-file
      exit 2
      ;;
  esac
fi

# --- always writable --------------------------------------------------------
# Checked BEFORE the configuration guard below, and that ordering is
# load-bearing in both directions:
#
#   - These rules must come first, or an unconfigured install cannot be
#     repaired: the hook would refuse the write to PROFILE.md that fixes it.
#   - The SOURCE-ROOT test must come after, because an unsubstituted
#     {{SOURCE_ROOTS_REGEX}} matches nothing, and testing it early would
#     silently allow every source write while reporting success.
#
# So: allow the repair path unconditionally, then refuse to judge anything else
# until the hook knows what it is guarding.
#
# --- red evidence is frozen during CREATE -----------------------------------
# Checked BEFORE both test-allow rules below (location and filename), because
# either one would otherwise wave a frozen file straight through: a recorded
# red test is exactly as freezable inside TEST_ROOT as it is beside its
# source. `gate.sh test --red-cmd` runs the failing test and records which
# file(s) produced it; weakening that test until it passes is not the same as
# making the code correct, and a direct Edit is the one door `advance
# verify`'s re-run cannot see coming -- it only re-checks at the NEXT
# transition, by which point the edit already happened.
#
# One grep, not a parse, before paying for anything more: a repo that has
# never run `test --red-cmd` has no "red_files" key at all, and pays nothing
# extra on every test-file edit -- the common case during CREATE, which is
# most of them.
if [ -f "$GATE" ] && grep -q '"red_files"' "$GATE" 2>/dev/null; then
  case "$FILE" in
    docs/*|.claude/*|*.md) ;;   # never source, never frozen -- skip the rest
    *)
      RF_PHASE=""
      if command -v jq >/dev/null 2>&1; then
        RF_PHASE=$(jq -r '.phase // ""' "$GATE" 2>/dev/null) || RF_PHASE=""
      fi
      [ -n "$RF_PHASE" ] || RF_PHASE=$(grep -o '"phase"[[:space:]]*:[[:space:]]*"[^"]*"' "$GATE" 2>/dev/null \
        | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//')
      if [ "$RF_PHASE" = "create" ]; then
        RED_FILES_RAW=""
        if command -v jq >/dev/null 2>&1; then
          RED_FILES_RAW=$(jq -r '.red_files // ""' "$GATE" 2>/dev/null) || RED_FILES_RAW=""
        fi
        [ -n "$RED_FILES_RAW" ] || RED_FILES_RAW=$(grep -o '"red_files"[[:space:]]*:[[:space:]]*"[^"]*"' "$GATE" 2>/dev/null \
          | head -1 | sed 's/.*:[[:space:]]*"//; s/"$//')
        case ",$RED_FILES_RAW," in
          *",$FILE,"*)
            echo "BLOCKED: $FILE is the recorded red evidence for this slice, frozen until" >&2
            echo "  verify. Weakening a failing test until it passes is not the same as" >&2
            echo "  making the code correct -- advance to verify, which re-runs the" >&2
            echo "  original command, instead of editing the test that proves it." >&2
            studio_log_gate gate-check BLOCK create "$FILE" frozen-red-file
            exit 2
            ;;
        esac
      fi
      ;;
  esac
fi
#
# ANCHORED, every one of them. The previous spelling included *test*|*Test*|*spec*
# matched anywhere in the path, so any source file whose NAME merely contained
# those letters was ungated -- measured on src/services/LatestReport.ts and
# src/http/InspectorController.ts, both of which walked straight through a
# closed gate. An allow rule has to name a location or a whole filename, never
# a substring of a path.
case "$FILE" in
  docs/*|.claude/*|*.md) exit 0 ;;
esac
# Case-SENSITIVE, unlike the guard below: this is an allow rule.
if [ -n "$TEST_ROOTS_RE" ] && [[ "$FILE" =~ $TEST_ROOTS_RE ]]; then
  exit 0
fi

# A TEST FILE, identified by the shape of its FILENAME rather than by where it
# sits. Go, Rust and most JS projects keep tests beside the code they cover, so
# a location-only rule means the TEST phase cannot write the failing test that
# the CREATE phase exists to turn green -- the pipeline would deadlock on its
# own contract. Matching the basename keeps that precise: `dues.test.ts` and
# `pay_test.go` are tests; `LatestReport.ts` and `InspectorController.ts` are
# not, and both still block.
case "${FILE##*/}" in
  *.test.*|*.spec.*|*_test.*|test_*|*Test.php|*Spec.php|*.Tests.cs|*Tests.cs|*Test.cs|conftest.py{{EXTRA_TEST_PATTERNS}}) exit 0 ;;
esac

if ! studio_guard "$SELF"; then
  echo "BLOCKED: IPTCVD Pipeline is not configured, so the phase gate cannot be" >&2
  echo "  trusted. Refusing to edit source. Fill docs/setup/PROFILE.md and run" >&2
  echo "  ./configure.sh, then ./verify.sh to confirm the gate fires." >&2
  exit 2
fi

# --- is this a guarded path at all? ----------------------------------------
#
# Matched case-INSENSITIVELY. On Windows and macOS `APP/Services/x.ts` IS
# `app/Services/x.ts` -- the same file, one spelling the gate could not see, and
# it walked straight past a closed gate when this was `grep -qE`. On a
# case-sensitive filesystem the -i widens the guard instead: a genuinely
# distinct `APP/` directory would also be gated. That is the fail-closed
# direction, which is the safe way to be wrong. CWE-178.
#
# Note the asymmetry with the allow rules above, which stay case-SENSITIVE.
# Widening a guard is safe; widening an allowlist is how you build a bypass.
GUARDED=0
if [ -n "$PROTECTED" ] && grep -qiE "$PROTECTED" <<<"$FILE"; then
  GUARDED=1
fi

# Still absolute? Root stripping failed (unexpected cwd or layout). Decide from
# path SEGMENTS rather than waving it through -- an unrecognised path shape must
# not become a silent bypass. The segment list is derived from the configured
# regex, so source roots are still declared in exactly one place.
case "$FILE" in
  /*|[A-Za-z]:/*)
    ROOTS="${PROTECTED#^}"; ROOTS="${ROOTS%'(/|$)'}"
    ROOTS="${ROOTS#\(}"; ROOTS="${ROOTS%\)}"
    FILE_LC=${FILE,,}
    OLDIFS="$IFS"; IFS='|'
    set -f
    for r in $ROOTS; do
      [ -n "$r" ] || continue
      # A `*` segment compiles to `[^/]+`; as a case pattern it is `*`, which
      # also crosses `/` -- wider, so the fail-closed direction. UNQUOTED so
      # that `*` matches; the ERE escapes configure.sh wrote (`Web\.Api`) read
      # as literal characters in a case pattern too.
      r="${r//'[^/]+'/*}"
      # shellcheck disable=SC2254
      case "$FILE_LC" in */${r,,}/*) GUARDED=1 ;; esac
    done
    set +f
    IFS="$OLDIFS"
    ;;
esac

[ "$GUARDED" = "1" ] || [ "$MANIFEST" = "1" ] || exit 0

# --- read the whole gate in ONE pass ---------------------------------------
# This hook is on the latency path of every Edit/Write. A version that spawned
# one parser per key cost ~1.7s per invocation and turned the self-test into a
# three-minute run that looked like a hang. One parse, six values.

unblock_hint() {
  echo "Complete and approve the plan and test phases, then record the decision:" >&2
  echo "  $(studio_script_cmd gate.sh) create --problem \"<what breaks>\" --red \"<the failing test, or n/a: why>\"" >&2
  echo "Reset at handoff:  $(studio_script_cmd gate.sh) idle" >&2
}

if [ ! -f "$GATE" ]; then
  echo "BLOCKED: no .claude/state/gate.json — treating this as no approved plan." >&2
  studio_log_gate gate-check BLOCK none "$FILE" no-gate-file
  unblock_hint
  exit 2
fi

gate_read_all() {
  # Same fall-through discipline as json_field: a present-but-broken parser
  # must not be able to hand back six empty strings. Here the consequence is
  # merely fail-closed rather than fail-open -- an empty phase blocks -- but a
  # gate that refuses every edit for a reason nobody can see is how the gate
  # gets switched off, which fails open in the end anyway.
  local out
  if command -v jq >/dev/null 2>&1; then
    out=$(jq -r '[.phase//"",.problem//"",.red//"",.scope//"",.reuse//"",.deps//""]|.[]' "$GATE" 2>/dev/null) \
      && [ -n "${out//[$'\n'[:space:]]/}" ] && { printf '%s\n' "$out"; return; }
  fi
  local py
  if py="$(command -v python3 2>/dev/null || command -v python 2>/dev/null)" && [ -n "$py" ]; then
    out=$("$py" -c 'import json,sys
sys.stdout.reconfigure(newline="")
try: d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception: d = {}
if not isinstance(d, dict): d = {}
for k in ("phase","problem","red","scope","reuse","deps"):
    v = d.get(k) or ""
    sys.stdout.write(str(v).replace(chr(10), chr(32)) + chr(10))' "$GATE" 2>/dev/null) \
      && [ -n "${out//[$'\n'[:space:]]/}" ] && { printf '%s\n' "$out"; return; }
  fi
  # ONE LINE PER KEY, always -- including for a key that is absent.
  #
  # The caller reads these six values with six sequential `read` calls, so a key
  # that prints nothing does not read as empty: it SHIFTS every value after it
  # up by one. A gate carrying problem/red/reuse but no `scope` therefore handed
  # `reuse` back as the scope answer and `deps` back as the reuse answer, and a
  # correctly-recorded plan was refused for a note that was plainly there.
  #
  # That fails closed, so it never shipped a bad change -- it just made a valid
  # plan unopenable, which is how a gate earns the reputation that gets it
  # switched off. It only appeared when both richer parsers were unavailable,
  # which is the branch least often exercised and most often shipped.
  local k v
  for k in phase problem red scope reuse deps; do
    v=$(grep -o "\"$k\"[[:space:]]*:[[:space:]]*\"\(\\\\.\|[^\"\\\\]\)*\"" "$GATE" 2>/dev/null \
        | head -1 | sed "s/^\"$k\"[[:space:]]*:[[:space:]]*\"//; s/\"$//; s/\\\\\"/\"/g" || true)
    printf '%s\n' "$v"
  done
}

{ IFS= read -r PHASE; IFS= read -r PROBLEM; IFS= read -r RED
  IFS= read -r SCOPE; IFS= read -r REUSE; IFS= read -r DEPS; } <<EOF
$(gate_read_all)
EOF
# Any parser may hand back a trailing CR on Windows; one strip covers all three.
PHASE=${PHASE%$'\r'}; PROBLEM=${PROBLEM%$'\r'}; RED=${RED%$'\r'}
SCOPE=${SCOPE%$'\r'}; REUSE=${REUSE%$'\r'}; DEPS=${DEPS%$'\r'}
[ -z "${PHASE:-}" ] && PHASE="idle"

# --- gate 1: phase ----------------------------------------------------------
# VERIFY is read-only for source. The block message below always said "only
# allowed in 'create'" -- this case just never matched what it claimed, and
# accepted verify too. The fix loop is now: `advance create` to reopen source,
# fix, then `advance verify` again, which slice 4's red-cmd re-run and re-hash
# both re-check on that exact transition. Each round trip shows up in
# gate-log.tsv, which is useful data on its own.
case "$PHASE" in
  create) ;;
  *)
    echo "BLOCKED: gate phase is '$PHASE'. Source edits are only allowed in 'create'." >&2
    echo "  file: $FILE" >&2
    studio_log_gate gate-check BLOCK "$PHASE" "$FILE" wrong-phase
    unblock_hint
    exit 2 ;;
esac

# --- gate 2: the plan must say what it is for -------------------------------
# Report every missing key at once. Blocking twice in a row over the same stage
# teaches the workflow worse than one message naming both.
MISSING=""
[ -z "${PROBLEM:-}" ] && MISSING="problem"
[ -z "${RED:-}" ] && MISSING="${MISSING:+$MISSING and }red"
if [ -n "$MISSING" ]; then
  echo "BLOCKED: the plan on record carries no $MISSING note." >&2
  echo "  file: $FILE" >&2
  echo "  problem = what breaks, and what is out of scope." >&2
  echo "  red     = the test that fails NOW, before the code exists, or \"n/a: <why>\"." >&2
  studio_log_gate gate-check BLOCK "$PHASE" "$FILE" "missing-$MISSING"
  unblock_hint
  exit 2
fi

# A KEY being present is not the same as it carrying an ANSWER.
# {"phase":"create","problem":"x","red":"x","reuse":"x"}, written by hand,
# used to open this gate: the check above only asked "is there a string
# here", and gate.sh's own `create` command refused those same one-character
# values through a SEPARATE floor that lived only in the CLI. A hand-written
# gate.json never went through gate.sh, so it never met that floor at all.
# studio_validate_notes is the one function both now call.
#
# Called DIRECTLY, not through $(...): a command substitution forks a
# subshell, and STUDIO_INVALID_KEY is a plain global specifically so a caller
# can read it back after the call -- a subshell's copy would vanish with it,
# and the function's own echo already goes straight to this hook's real
# stderr, which is exactly where a BLOCKED message belongs.
if ! studio_validate_notes "$PROBLEM" "$RED" "$REUSE" "$DEPS"; then
  echo "  file: $FILE" >&2
  studio_log_gate gate-check BLOCK "$PHASE" "$FILE" "invalid-${STUDIO_INVALID_KEY:-notes}"
  unblock_hint
  exit 2
fi

# --- gate 4: reaching OUTSIDE the codebase ---------------------------------
if [ "$MANIFEST" = "1" ]; then
  if [ -n "${DEPS:-}" ]; then
    studio_log_gate gate-check ALLOW "$PHASE" "$FILE" manifest
    exit 0
  fi
  echo "BLOCKED: dependency manifest edited with no deps decision on record." >&2
  echo "  file: $FILE" >&2
  echo "A dependency is the most expensive kind of reuse: transitive packages, a" >&2
  echo "CVE surface, a licence, and an upgrade obligation. Check what is already" >&2
  echo "here, then record the verdict alongside the plan:" >&2
  echo "  $(studio_script_cmd gate.sh) create --problem \"…\" --red \"…\" \\" >&2
  echo "    --deps \"<what you checked first, and why it does not cover this>\"" >&2
  echo "Lockfiles are NOT gated — a cold install is never blocked." >&2
  studio_log_gate gate-check BLOCK "$PHASE" "$FILE" missing-deps
  exit 2
fi

# --- gate 3: the birth of a new shared surface -----------------------------
# A path that already exists is an edit, never a new surface. Editing an
# existing file is never blocked by this -- only creating a new one.
NEW_SURFACE=0
if [ -n "$SHARED_SURFACE" ] && [ ! -e "$FILE" ]; then
  grep -qE "$SHARED_SURFACE" <<<"$FILE" && NEW_SURFACE=1
fi

if [ "$NEW_SURFACE" = "1" ] && [ -z "${REUSE:-}" ]; then
  echo "BLOCKED: new shared surface with no reuse decision on record." >&2
  echo "  file: $FILE" >&2
  echo "Ask what already exists before adding a fifth one, then record the" >&2
  echo "verdict alongside the plan you already have:" >&2
  echo "  $(studio_script_cmd gate.sh) create --problem \"…\" --red \"…\" \\" >&2
  echo "    --reuse \"<reuse X / extend X / new because X cannot Y>\"" >&2
  studio_log_gate gate-check BLOCK "$PHASE" "$FILE" missing-reuse
  exit 2
fi

# --- gate 5: the plan's file map ---------------------------------------------
# Checked after the manifest gate on purpose: a manifest is governed by `deps`,
# which is its own stated decision, and is never part of a file map anyway.
#
# Each entry is a bash glob matched against the SAME normalised path every
# other rule here judges, so `src/services/*` covers everything beneath it
# (`*` crosses `/` in a case pattern). Matched case-SENSITIVELY, like every
# allow rule in this file: a scope is an allowlist, and widening an allowlist
# is how a bypass gets built. An absolute path that root stripping could not
# reduce is tried as `*/<entry>` so a real in-scope file is not refused for
# its spelling; anything else outside the list fails closed.
#
# An ABSENT scope is not enforced -- a gate opened before this existed, or a
# Pro slice whose plan is one file, must keep working. The phase skills record
# it from the plan's file map; `gate.sh show` makes a missing one visible.
if [ -n "${SCOPE:-}" ]; then
  IN_SCOPE=0
  OLDIFS="$IFS"; IFS=','
  set -f   # the entries are patterns to MATCH, never globs to expand here
  for pat in $SCOPE; do
    pat="${pat#"${pat%%[![:space:]]*}"}"; pat="${pat%"${pat##*[![:space:]]}"}"
    pat="${pat#./}"
    [ -n "$pat" ] || continue
    # shellcheck disable=SC2254
    case "$FILE" in $pat) IN_SCOPE=1; break ;; esac
    case "$FILE" in /*|[A-Za-z]:/*)
      # shellcheck disable=SC2254
      case "$FILE" in */$pat) IN_SCOPE=1; break ;; esac ;;
    esac
  done
  set +f
  IFS="$OLDIFS"
  if [ "$IN_SCOPE" = 0 ]; then
    echo "BLOCKED: $FILE is outside the plan's file map." >&2
    echo "  scope on record: $SCOPE" >&2
    echo "If the plan missed a file, that is a finding, not a detour: stop and report" >&2
    echo "it to whoever owns the plan. Once the plan is amended, record the new map:" >&2
    echo "  $(studio_script_cmd gate.sh) scope \"<the plan's file map, comma-separated>\"" >&2
    studio_log_gate gate-check BLOCK "$PHASE" "$FILE" out-of-scope
    exit 2
  fi
fi

studio_log_gate gate-check ALLOW "$PHASE" "$FILE" ""
exit 0
