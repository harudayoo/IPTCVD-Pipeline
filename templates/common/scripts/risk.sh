#!/usr/bin/env bash
# What in this slice's diff needs a deliberate security answer?
#
#   bash .claude/scripts/risk.sh            # areas touched, file:line evidence,
#                                           # and the questions to answer
#   bash .claude/scripts/risk.sh --names    # the area names only, one per line
#   bash .claude/scripts/risk.sh --base REF # diff from REF, not the slice's base
#
# It reads the CHANGED LINES, added and removed, not only file names: a
# neutrally named helper can hold the permission check, and deleting one is as
# risky as writing one. The diff runs from the commit the slice started on
# (`base` in gate.json), so work committed mid-slice still counts.
#
# gate.sh calls this. A slice that touches an area cannot leave VERIFY until
# verification.md answers for it, and the /fix lane refuses it outright.
#
# It is a pattern match, so read it as a floor. It says where to look, not that
# the code is wrong, and finding nothing does not prove a change is safe. Test
# files, docs, lockfiles and comment-only lines are skipped.
#
# Exit: 0 = classified (even if nothing was found), 3 = no git repository here.
set -uo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
GUARD_SH="$(dirname "$SELF")/../hooks/_guard.sh"
[ -f "$GUARD_SH" ] || { echo "risk.sh: cannot find $GUARD_SH" >&2; exit 1; }
# shellcheck source=/dev/null
. "$GUARD_SH"
studio_locate "$SELF"
cd "$STUDIO_PROJECT" || exit 1
TEST_RE="{{TEST_ROOTS_REGEX}}"

NAMES=0; BASE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --names) NAMES=1 ;;
    --base)  shift; BASE="${1:-}" ;;
    -h|--help) sed -n "2,$(( $(grep -n '^set -u' "$SELF" | head -1 | cut -d: -f1) - 1 ))p" "$SELF" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown flag: $1" >&2; exit 1 ;;
  esac
  [ $# -gt 0 ] && shift
done
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "risk.sh: no git repository, nothing to diff." >&2; exit 3; }

if [ -z "$BASE" ] && [ -f "$STUDIO_STATE/gate.json" ]; then
  BASE=$(json_field "$(cat "$STUDIO_STATE/gate.json")" base 2>/dev/null)
fi
if [ -n "$BASE" ] && ! git cat-file -e "$BASE^{commit}" 2>/dev/null; then
  echo "risk.sh: base $BASE is gone; using HEAD, so commits made in this slice are not covered." >&2
  BASE=""
fi
if [ -z "$BASE" ]; then
  # A repository with no commit yet diffs against the empty tree.
  BASE=$(git rev-parse -q --verify HEAD 2>/dev/null) || BASE=$(git hash-object -t tree /dev/null)
fi

T=$(mktemp -d 2>/dev/null || mktemp -d -t risk) || exit 1
trap 'rm -rf "$T"' EXIT INT TERM HUP

skip() {  # files whose content is not the product's code
  case "/$1" in
    */.claude/*|/docs/*|*.md|*.mdx|*.txt|*.lock|*-lock.json|*-lock.yaml|*/go.sum|*.min.js|*.map|*.svg|*.css|*.snap)
      [ "${1##*/}" = requirements.txt ] || return 0 ;;
  esac
  case "${1##*/}" in
    *.test.*|*.spec.*|*_test.*|test_*|*Test.php|*Spec.php|*.Tests.cs|*Tests.cs|*Test.cs|conftest.py{{EXTRA_TEST_PATTERNS}}) return 0 ;;
  esac
  [ -n "$TEST_RE" ] && grep -qE "$TEST_RE" <<<"$1" && return 0
  return 1
}

G="git -c core.quotePath=false"
$G diff --name-only --no-renames "$BASE" -- > "$T/tracked" 2>/dev/null || { echo "risk.sh: git diff failed." >&2; exit 1; }
$G ls-files -o --exclude-standard > "$T/untracked"
: > "$T/paths"; : > "$T/new"
while IFS= read -r f; do skip "$f" || printf '%s\n' "$f" >> "$T/paths"; done < "$T/tracked"
# An empty new file (a placeholder, an __init__) declares nothing yet.
while IFS= read -r f; do [ -s "$f" ] || continue; skip "$f" || { printf '%s\n' "$f" >> "$T/paths"; printf '%s\n' "$f" >> "$T/new"; }; done < "$T/untracked"

# lines: <file>:<line><TAB><+|-><text>. Hunk counts, not prefixes, decide what
# is content: a removed line that starts with "-- " prints as a "--- " header.
: > "$T/lines"
if [ -s "$T/paths" ]; then
  $G diff -U0 --no-color --no-ext-diff --no-textconv --no-renames --src-prefix=a/ --dst-prefix=b/ "$BASE" -- 2>/dev/null \
  | LC_ALL=C awk -v keep="$T/paths" '
      BEGIN { while ((getline p < keep) > 0) ok[p] = 1 }
      del > 0 && /^-/ { if (f in ok) print f ":" o "\t-" substr($0, 2); o++; del--; next }
      add > 0 && /^\+/ { if (f in ok) print f ":" n "\t+" substr($0, 2); n++; add--; next }
      /^--- / { sub(/\t$/, ""); old = substr($0, 7); next }
      /^\+\+\+ / { sub(/\t$/, ""); f = ($0 == "+++ /dev/null") ? old : substr($0, 7); next }
      /^@@ / {
        split($2, a, ","); split($3, b, ",")
        o = substr(a[1], 2) + 0; n = substr(b[1], 2) + 0
        del = (a[2] == "") ? 1 : a[2] + 0; add = (b[2] == "") ? 1 : b[2] + 0
      }' >> "$T/lines"
  while IFS= read -r f; do
    [ -f "$f" ] && grep -Iq . "$f" 2>/dev/null || continue
    F="$f" LC_ALL=C awk '{ print ENVIRON["F"] ":" FNR "\t+" $0 }' "$f"
  done < "$T/new" >> "$T/lines"
  # Comment-only lines describe code; they are not it. A line that closes a
  # comment and then carries on is code. The trailing space lets a pattern ask
  # for "not a letter next" at the end of a line.
  LC_ALL=C awk '{
      t = substr($0, index($0, "\t") + 2)
      if (t ~ /^[ \t]*(\/\/|#( |$|!)|\/?\*( |\*|\/|$)|-- |<!--)/ && t !~ /(\*\/|-->)[ \t]*[^ \t]/) next
      print $0 " "
    }' "$T/lines" > "$T/code"
else
  : > "$T/code"
fi

FOUND=0
# area <name> <line regex> <path regex> <questions...>
area() {
  local name="$1" re="$2" pre="$3" hits; shift 3
  hits=$( { [ -n "$pre" ] && grep -iE "$pre" "$T/paths" | sed 's/$/  (by name)/'
            [ -n "$re" ]  && LC_ALL=C grep -iE $'\t.*('"$re)" "$T/code" | tr '\t' ' ' | cut -c1-140; } 2>/dev/null )
  [ -n "$hits" ] || return 0
  FOUND=$((FOUND + 1))
  if [ "$NAMES" = 1 ]; then printf '%s\n' "$name"; return 0; fi
  printf '\n%s  (%s)\n' "$name" "$(grep -c . <<<"$hits") match(es)"
  head -5 <<<"$hits" | sed 's/^/  /'
  printf '  ? %s\n' "$@"
}

[ "$NAMES" = 1 ] || echo "risk: changes since $(git rev-parse --short "$BASE" 2>/dev/null || echo "$BASE")"

area auth \
  'authori[sz]|authenticat|is_?admin|log_?(in|out)|sign_?in([^g]|_?google)|passw|session[_.]?(id|token|start|destroy|regenerate)|req(uest)?\.session|(access|refresh|id|auth|reset)_?token|bearer|jwt|oauth|csrf|[^a-z]cors|cookie|has_?role|\.role|permission|current_?user|tenant|impersonat' \
  '(^|/)[^/]*(auth([^o]|ori[sz]|$)|login|passw|session|permission|guard|jwt|tenant)[^/]*(/|$)|polic(y|ies)' \
  'Is the check on the server, at every entry point this change adds or alters?' \
  'Does it use the one resolver for "what may this actor do", not a raw field?' \
  'If a check was removed or loosened, what replaces it?' \
  'What happens with no session, an expired one, and another tenant'"'"'s?'
area payments \
  'stripe|paypal|braintree|adyen|payment|refund|payout|invoice|billing|charge_?(id|card|customer|amount)|checkout[_.]?(session|total|cart|url)' \
  'payment|billing|checkout|invoice|refund' \
  'Is the amount computed on the server and never taken from the client?' \
  'Can a retry or a double submit charge or refund twice?' \
  'Is the provider callback verified by signature before it changes state?'
area personal-data \
  '\.e_?mail[^a-z]|["'"'"']e_?mail["'"'"']|e_?mail_?address|user_?email|phone_?(number|no)|date_?of_?birth|birth_?date|[^a-z]dob[^a-z]|[^a-z]ssn[^a-z]|national_?id|passport|home_?address|medical|diagnos|patient|salary|credit_?card|card_?number|iban' \
  'patient|customer_?data|pii' \
  'Who can now read this data that could not before, and is that intended?' \
  'Does it reach a log, an error report, an export, a URL or a third party?' \
  'Is only what is needed selected and returned?'
area data-access \
  'select .* from |insert into |update .* set |delete from |\.(query|execute|raw|query_?raw|execute_?raw|find_?unique|find_?first|find_?many|find_?one|find_?by[a-z_]*|find_?or_?fail|where|where_?raw|aggregate)(<[^>]*>)?\(' \
  '(^|/)(models?|entities|dao|repositories)/|repository' \
  'Can a caller pass another owner'"'"'s id? Trace one query to its scope filter.' \
  'Is every value bound as a parameter, with nothing concatenated into SQL?' \
  'Is the result bounded, and does the filter have an index at real data size?'
area migration \
  '(create|alter|drop|truncate) (table|column|index)|drop_?(table|column)|rename_?column' \
  '(^|/)(migrations?|migrate)/|schema\.(prisma|rb|sql)$' \
  'Does the old code still run while this is half deployed?' \
  'Was up, down, up executed, and what is lost on the way down?' \
  'Does it lock or rewrite a large table?'
area endpoint \
  '(app|router|server|fastify|api)\.(get|post|put|patch|delete|route|all)\(|route::|@(get|post|put|patch|delete|request)(mapping)?\(|\[http(get|post|put|patch|delete)|export (async )?(function|const) (get|post|put|patch|delete)[^a-z]|webhook' \
  '(^|/)(pages/api|webhooks?)/|(^|/)route\.[jt]s$|(^|/)routes(/|\.)' \
  'Who may call it, and where is that enforced?' \
  'Is input validated against a schema, with size and rate limits?' \
  'Does a published contract change for existing callers?'
area code-execution \
  '(^|[^a-z_.])(eval|exec|system|popen|spawn|shell_exec|passthru)\(|new function\(|child_process|exec(sync|file)\(|spawnsync|subprocess|os\.system|exec\.command|innerhtml|dangerouslysetinnerhtml|v-html|\{!!|html_safe|unserialize\(|pickle\.load|yaml\.load\(|multer|move_uploaded_file' \
  '' \
  'Can any part of this value come from a user, a file or another service?' \
  'What escapes or constrains it, and is that specific to this destination?'
area secrets \
  'api_?key|secret|private_?key|credential|encrypt|decrypt|bcrypt|argon2|scrypt|hmac|create_?(hash|cipher)|[^a-z]md5[^a-z]|[^a-z]sha1[^a-z]' \
  '(^|/)\.env|secret|credential|crypt|\.(pem|key)$' \
  'Is the value read from the environment, and absent from source, logs and client code?' \
  'Is the algorithm current, and the comparison constant-time where it matters?'
area dependency \
  '' \
  '(^|/)(package\.json|composer\.json|Cargo\.toml|go\.mod|pyproject\.toml|requirements\.txt|Gemfile|build\.gradle(\.kts)?|pom\.xml|[^/]*\.csproj)$' \
  'What was checked first, and is it maintained and licensed for this use?' \
  'Did the dependency audit command run on it, and what did it report?'

[ "$NAMES" = 1 ] && exit 0
if [ "$FOUND" = 0 ]; then
  echo "nothing matched. That is not proof the change is safe; review it as usual."
else
  cat <<'NOTE'

Answer each area in docs/specs/<slug>/verification.md, one line each:
  - <area>: PASS <file:line> <what makes it safe>
  - <area>: n/a: <why this match is not that kind of change>
  - <area>: BLOCKER <file:line> <what is wrong>
NOTE
fi
exit 0
