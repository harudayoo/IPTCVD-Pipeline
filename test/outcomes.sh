#!/usr/bin/env bash
#
# Are outcomes counted, once each, as what they were?
#
# The report is read as "is this pipeline working", so the failures that matter
# are the flattering ones: a slice that closes uncounted, an escaped bug filed
# as something milder, a merge that doubles the good months.
#
#   bash test/outcomes.sh
#
set -uo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
ok()  { printf '  \033[32mok  \033[0m %s\n' "$1"; PASS=$((PASS+1)); }
bad() { printf '  \033[31mFAIL\033[0m %s\n       want: %s\n       got:  %s\n' "$1" "$2" "$3"; FAIL=$((FAIL+1)); }
head_() { printf '\n\033[1m%s\033[0m\n' "$1"; }
W="$(mktemp -d)"
trap 'cd /; rm -rf "$W"' EXIT INT TERM HUP
mkdir -p "$W/.claude/hooks" "$W/.claude/scripts" "$W/.claude/state" "$W/src" "$W/docs/specs/dues/evidence"
cp "$SRC"/templates/common/hooks/{_guard,prompt-context}.sh "$W/.claude/hooks/"
for s in gate risk outcomes; do
  sed -e 's|{{EXTRA_TEST_PATTERNS}}||g; s|{{TEST_ROOTS_REGEX}}|^(tests)/|g' \
    "$SRC/templates/common/scripts/$s.sh" > "$W/.claude/scripts/$s.sh"
done
cd "$W" || exit 1
git init -q .; git config user.name t; git config user.email t@example.invalid; git config commit.gpgsign false
echo 'export const a = 1' > src/a.ts; echo '# P' > docs/specs/dues/plan.md; echo '# V' > docs/specs/dues/verification.md
git add -A; git commit -qm base
GS="bash .claude/scripts/gate.sh"; OS="bash .claude/scripts/outcomes.sh"; T=.claude/state/outcomes.tsv
N=(--problem "Dues export drops the currency column" --red "n/a: fixture with no behaviour to pin")
q() { "$@" >/dev/null 2>&1; }
say() { printf '{"prompt":"%s"}' "$1" | bash .claude/hooks/prompt-context.sh >/dev/null 2>&1; }
rows() { [ -f "$T" ] && grep -c . "$T" || echo 0; }
col() { tail -1 "$T" 2>/dev/null | cut -f"$1"; }
is() { [ "$2" = "$3" ] && ok "$1" || bad "$1" "$2" "$3"; }
rc() { local l="$1" want="$2" got; shift 2; "$@" >/dev/null 2>&1; got=$?; is "$l" "exit $want" "exit $got"; }
has() { grep -qE -- "$2" <<<"$3" && ok "$1" || bad "$1" "$2" "$3"; }

head_ "1. What closes a slice"
has "nothing yet is said plainly" "no closed slices" "$($OS)"
q $GS plan --slug dues; say "approve plan"; q $GS create "${N[@]}"; q $GS idle
is "stopping half way is not an outcome" 0 "$(rows)"
q $GS plan --slug dues; q $GS create "${N[@]}"; q $GS advance verify
q $GS advance create; q $GS advance verify; q $GS test; q $GS create "${N[@]}"; q $GS advance verify
say "approve verify"; q $GS advance document; q $GS idle
is "a finished slice is one row" 1 "$(rows)"
is "with its name" dues "$(col 2)"
is "how often it was sent back" 2 "$(col 4)"
is "and its problem" "Dues export drops the currency column" "$(col 10)"
q $GS idle
is "closing twice counts once" 1 "$(rows)"
q $GS plan --slug dues; q $GS create "${N[@]}"; q $GS advance verify; q $GS document; q $GS idle
is "the next slice starts from zero" 0 "$(col 4)"
is "and the bare document command keeps the problem" "Dues export drops the currency column" "$(col 10)"

head_ "2. What a bug fix has to say"
red() { echo "$1" > src/x.test.ts; q $GS test --red-cmd 'grep -q done src/a.ts || { echo FAIL; false; }'; q $GS scope src/a.ts; say "approve fix"; }
red one; F=(bash .claude/scripts/gate.sh fix --problem "Dues export drops the currency column")
rc "/fix needs both answers" 1 "${F[@]}"
rc "not one of them" 1 "${F[@]}" --found-by client
rc "a finder off the list is refused" 1 "${F[@]}" --found-by bob --from dues
rc "a slice that does not exist is refused" 1 "${F[@]}" --found-by client --from deus
rc "a phase off the list is refused" 1 "${F[@]}" --found-by client --from dues --missed luck
rc "and so is a flag with no value" 1 "${F[@]}" --found-by client --from
rc "a full answer opens it" 0 "${F[@]}" --found-by client --from dues --missed review
echo 'export const done = 1' >> src/a.ts
q $GS advance verify; q $GS idle
is "the row is written when the fix closes" "fix client dues review" "$(col 3) $(col 6) $(col 7) $(col 8)"
rc "create refuses half an answer" 1 $GS create "${N[@]}" --found-by client
q $GS plan --slug dues; q $GS create "${N[@]}" --found-by production --from before
q $GS advance verify; q $GS test; q $GS create "${N[@]}"; q $GS advance verify; q $GS advance document; q $GS idle
is "a full slice carries the answer to the end, through a re-test" "production before unclear" "$(col 6) $(col 7) $(col 8)"
q $GS plan --slug dues; q $GS create "${N[@]}"; q $GS advance verify; q $GS advance document; q $GS idle
is "and does not leak into the next one" "- - -" "$(col 6) $(col 7) $(col 8)"

head_ "3. The sums"
row() { printf '%s-05T00:00:00Z\t%s\t%s\t%s\t%s\t%s\t%s\t%s\tabc\tp\n' "$@"; }
{ row 2026-12 b full 0 - - - -
  row 2026-11 a full 0 auth, - - -
  row 2026-11 c full 2 - - - -
  row 2026-11 a full 0 auth, - - -
  row 2026-12 - fix 0 auth,data-access client a review
  row 2026-12 - fix 0 - production unknown review
  row 2026-12 - fix 0 - qa a test
  row 2026-12 - fix 0 auth client before plan; } > "$T"
OUT=$($OS)
has "a row merged in twice counts once"       '^2026-11 +2 +50% +0 +0 +0$' "$OUT"
has "each kind of bug lands in its column"    '^2026-12 +1 +100% +2 +1 +1$' "$OUT"
has "the rate leaves out older and internal"  'per 10 shipped: 6\.7  \(2 of 3\)' "$OUT"
has "small numbers carry a warning"           'too few to call this a trend' "$OUT"
has "the phase that missed them"              'missed it +review \(2\)$' "$OUT"
has "the areas, not counting older bugs"      'area +auth \(1\), data-access \(1\)$' "$OUT"
has "the slice they came from"                'slice +a \(1\)$' "$OUT"
has "and the ones nobody could place"         'origin unknown +1$' "$OUT"
is  "--list shows every row once, in order" 7 "$($OS --list | grep -c '^2026')"
for i in 1 2 3 4 5 6 7 8 9 10; do row 2026-10 "s$i" full 0 - - - -; done > "$T"
grep -q "too few" <<<"$($OS)" && bad "ten is enough to drop the warning" "no warning" "$($OS)" || ok "ten is enough to drop the warning"
has "no escaped bugs reads as zero" 'per 10 shipped: 0\.0  \(0 of 10\)' "$($OS)"

printf '\n\033[1m%s passed, %s failed\033[0m\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
