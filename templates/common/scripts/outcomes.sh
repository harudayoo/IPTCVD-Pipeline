#!/usr/bin/env bash
# Is the pipeline shipping fewer bugs than it used to?
#
#   bash .claude/scripts/outcomes.sh          # month by month, then what to fix
#   bash .claude/scripts/outcomes.sh --list   # every closed slice, newest last
#
# Reads .claude/state/outcomes.tsv. gate.sh writes one row when a slice closes
# from DOCUMENT, or a /fix from VERIFY, so nobody has to remember to. A fix also
# carries who found the bug, which slice it came from, and which phase should
# have caught it.
#
# "Escaped" is the number to watch: bugs a client or production found in work
# that went through this pipeline. Bugs older than the pipeline are listed apart,
# because they say nothing about it.
#
# It counts what was closed through the gate. A bug nobody fixed here, a hotfix
# made outside a session, or a slice abandoned half way is not in it.
#
# Columns: closed, slice, lane, rounds, risk, found_by, origin, missed, commit,
# problem. `rounds` is how often VERIFY sent the slice back.
set -uo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
GUARD_SH="$(dirname "$SELF")/../hooks/_guard.sh"
[ -f "$GUARD_SH" ] || { echo "outcomes.sh: cannot find $GUARD_SH" >&2; exit 1; }
# shellcheck source=/dev/null
. "$GUARD_SH"
studio_locate "$SELF"
F="$STUDIO_STATE/outcomes.tsv"
case "${1:-}" in
  ""|--list) ;;
  -h|--help) sed -n "2,$(( $(grep -n '^set -u' "$SELF" | head -1 | cut -d: -f1) - 1 ))p" "$SELF" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown flag: $1" >&2; exit 1 ;;
esac
[ -s "$F" ] || { echo "no closed slices on record yet"; exit 0; }

# merge=union keeps both branches' rows, in no particular order and sometimes
# twice, so sort and de-duplicate before counting anything.
if [ "${1:-}" = "--list" ]; then
  LC_ALL=C sort -u "$F" | awk -F'\t' '{
    printf "%s  %-20s %s%s%s\n", substr($1,1,10), $2, ($3=="fix" ? "fix, " : ""), "sent back " $4 "x", ($5!="-" ? ", risk: " $5 : "")
    if ($6 != "-") printf "    bug found by %s, from %s, missed by %s\n", $6, $7, $8
    if ($10 != "") printf "    %s\n", $10 }'
  exit 0
fi

LC_ALL=C sort -u "$F" | awk -F'\t' '
  {
    m = substr($1,1,7); if (!(m in seen)) { seen[m] = 1; months[++n] = m }
    bug = ($6 != "-")
    if (!bug) { work[m]++; W++; if ($4 + 0 == 0) { clean[m]++ } }
    else if ($7 == "before") { old[m]++; O++ }
    else {
      if ($6 == "client" || $6 == "production") { esc[m]++; E++; miss[$8]++; if ($7 != "unknown") from[$7]++; else U++
        k = split($5, a, ","); for (i = 1; i <= k; i++) if (a[i] != "" && a[i] != "-") area[a[i]]++ }
      else { own[m]++; I++ }
    }
  }
  function top(arr, label,   k, b, c, i, line) {
    for (i = 0; i < 5; i++) {
      b = ""; for (k in arr) if (b == "" || arr[k] > arr[b] || (arr[k] == arr[b] && k < b)) b = k
      if (b == "") break
      line = line (line == "" ? "" : ", ") b " (" arr[b] ")"; delete arr[b]
    }
    if (line != "") printf "  %-22s %s\n", label, line
  }
  END {
    printf "%-9s %7s %12s %9s %9s %9s\n", "month", "shipped", "first time", "escaped", "internal", "older"
    for (i = 1; i <= n; i++) { m = months[i]
      printf "%-9s %7d %12s %9d %9d %9d\n", m, work[m], work[m] ? int(100 * clean[m] / work[m] + 0.5) "%" : "-", esc[m], own[m], old[m] }
    print ""
    print "shipped = changes closed, bug fixes not counted.  first time = VERIFY never sent it back."
    print "escaped = found by a client or in production.  internal = found by QA or a developer."
    print "older = the bug predates the pipeline."
    if (W) printf "\nescaped per 10 shipped: %.1f  (%d of %d)\n", 10 * E / W, E, W
    if (W < 10) print "Under 10 changes shipped: too few to call this a trend."
    if (E) { print "\nWhere the escaped ones came from:"
      top(miss, "phase that missed it"); top(area, "sensitive area"); top(from, "slice")
      if (U) printf "  %-22s %d\n", "origin unknown", U }
  }'
