#!/usr/bin/env bash
# UserPromptSubmit: one or two lines in front of every prompt -- the gate phase,
# and in the external layout, where the pipeline lives. And the only place an
# approval is recorded, because this is the only input the model does not write.
#
# WHY EVERY PROMPT, not only at session start: the field report this answers
# was an agent that followed the pipeline, drifted, was told where the pipeline
# files were, followed it again, and drifted again. SessionStart covers a new
# session, /clear and /compact; it does not cover a long session in which the
# start of the context has simply stopped being attended to. Claude Code adds
# this hook's stdout to context on every prompt, so the phase and the location
# are always the most recent thing the model was told, not the oldest.
#
# Cost is the reason it stays this short: ~60 tokens a prompt, against a
# pipeline whose whole account is kept in tokens. The long form is
# studio_brief at SessionStart; this is the reminder, not the manual.
#
# Fails OPEN and SILENT: a hook that errors on UserPromptSubmit shows the user
# an error on every message, and a reminder is not worth that.
set -uo pipefail
SELF="${BASH_SOURCE[0]}"
# shellcheck source=/dev/null
. "$(dirname "$SELF")/_guard.sh" 2>/dev/null || exit 0
studio_locate "$SELF"
# Read by studio_log_gate in _guard.sh.
# shellcheck disable=SC2034
STUDIO_LOG_STATE="$STUDIO_STATE"
INPUT=$(cat 2>/dev/null || true)

# "approve", "approve plan", "Approved.", "approve plan: ship it Monday".
# The WHOLE prompt has to be the approval. "approved, but rename the column" is
# a change request, and "should I approve plan?" is a question.
#
# typed_text <prompt> -- the prompt without what an editor put in front of it.
# The VS Code and JetBrains extensions prepend the open file and the selection:
#   <ide_opened_file>The user opened ...</ide_opened_file>
#   <ide_selection>The user selected ...</ide_selection>
# Cut at the LAST closing tag, as Claude Code does. A selection is file content,
# and a file can hold "</ide_selection>" and "approve plan" on the next line;
# cutting at the first tag would take that as typed by the user.
typed_text() {
  local s="$1" a b
  case "$s" in
    "<ide_opened_file>The user "*|"<ide_selection>The user "*) ;;
    *) printf '%s' "$s"; return 0 ;;
  esac
  a="${s##*</ide_opened_file>}"; b="${s##*</ide_selection>}"
  [ "${#b}" -lt "${#a}" ] && a="$b"
  # No closing tag at all: nothing here is known to be typed.
  [ "$a" != "$s" ] || return 0
  # The shell JSON fallback leaves \n as two characters.
  while :; do case "$a" in
    [[:space:]]*) a="${a#?}" ;;
    '\n'*|'\r'*) a="${a#??}" ;;
    *) break ;;
  esac; done
  printf '%s' "$a"
}

record_approval() {
  local prompt low what="" note="" phase slug lane gate t target hash who sha dir="$STUDIO_STATE"
  prompt=$(typed_text "$(json_field "$INPUT" prompt)")
  prompt="${prompt%$'\r'}"
  case "$prompt" in *$'\n'*) return 0 ;; esac
  low=$(printf '%s' "$prompt" | tr '[:upper:]' '[:lower:]')
  [[ "$low" =~ ^[[:space:]]*approved?([^a-z]|$) ]] || return 0
  if [[ "$low" =~ ^[[:space:]]*approved?([[:space:]]+(the[[:space:]]+)?(idea|plan|tests?|create|code|verify|verification|fix))?[[:space:]]*([.!]?[[:space:]]*|:[[:space:]]*(.+))$ ]]; then
    what="${BASH_REMATCH[3]}"
    [ -n "${BASH_REMATCH[5]}" ] && note="${prompt#*:}"
  else
    echo "Approval NOT recorded: the message says more than the approval. Tell the user: to approve, send only  approve <idea|plan|test|create|verify|fix>  (a note may follow a colon)."
    return 0
  fi
  case "$what" in tests) what="test" ;; code) what=create ;; verification) what=verify ;; esac

  gate=$(cat "$dir/gate.json" 2>/dev/null) || gate=""
  phase=$(studio_gate_phase "$dir/gate.json")
  slug=$(json_field "$gate" slug); lane=$(json_field "$gate" lane)
  if [ -z "$what" ]; then
    case "$phase" in
      plan)   what=plan; [ -n "$(studio_approval_target plan "$slug")" ] || what=idea ;;
      test)   if [ -n "$slug" ]; then what="test"; else what=fix; fi ;;
      create) if [ "$lane" = fix ]; then what=fix; else what=create; fi ;;
      verify) what=verify ;;
      *) echo "Approval NOT recorded: no slice is waiting for one (phase: $phase)."; return 0 ;;
    esac
  fi
  [ "$what" = fix ] && slug=""
  t=$(studio_approval_target "$what" "$slug")
  if [ -z "$t" ]; then
    echo "Approval NOT recorded: there is no $what artifact on disk to approve${slug:+ for slice $slug}. Say what is missing; run  $(studio_script_cmd gate.sh) next"
    return 0
  fi
  target="${t%$'\t'*}"; hash="${t##*$'\t'}"
  who=$(cd "$STUDIO_PROJECT" 2>/dev/null && printf '%s <%s>' "$(git config user.name)" "$(git config user.email)")
  [ "$who" != " <>" ] || who="unidentified (git user.name is not set)"
  sha=$(cd "$STUDIO_PROJECT" 2>/dev/null && git rev-parse -q --verify HEAD 2>/dev/null) || sha="-"
  note=$(printf '%s' "$note" | tr '\t\r' '  ' | sed 's/^ *//' | cut -c1-300)
  if printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
       "$(printf '%s' "$who" | tr '\t' ' ')" "${slug:--}" "$what" "$target" "$hash" "$sha" "$note" \
       >> "$dir/$STUDIO_APPROVALS" 2>/dev/null; then
    echo "Approval recorded: $what (${target}) by $who. It covers that content exactly: do not edit it now, or it needs approving again."
    studio_log_gate prompt-context APPROVE "$phase" "${slug:--}" "$what"
  else
    echo "Approval NOT recorded: could not write $dir/$STUDIO_APPROVALS. Tell the user."
  fi
}
record_approval 2>/dev/null || true
studio_brief "$(studio_gate_phase "$STUDIO_STATE/gate.json")" 2>/dev/null || true
exit 0
