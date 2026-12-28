#!/usr/bin/env bash
#
# Does the risk check see what is in the diff, and does the gate act on it?
#
# Two ways to get this wrong, and both end with the check being ignored: a
# risky change that reads as ordinary, and an ordinary one that is called risky
# until nobody reads the answer. So every area has a line that must match, and
# the look-alikes that once matched by accident must not.
#
#   bash test/risk.sh
#
set -uo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
ok()  { printf '  \033[32mok  \033[0m %s\n' "$1"; PASS=$((PASS+1)); }
bad() { printf '  \033[31mFAIL\033[0m %s\n       want: %s\n       got:  %s\n' "$1" "$2" "$3"; FAIL=$((FAIL+1)); }
head_() { printf '\n\033[1m%s\033[0m\n' "$1"; }
W="$(mktemp -d)"
trap 'cd /; rm -rf "$W"' EXIT INT TERM HUP

mkdir -p "$W/.claude/scripts" "$W/.claude/state" "$W/.claude/hooks" "$W/src" "$W/tests"
cp "$SRC/templates/common/hooks/_guard.sh" "$SRC/templates/common/hooks/prompt-context.sh" "$W/.claude/hooks/"
for s in gate risk; do
  sed -e 's|{{EXTRA_TEST_PATTERNS}}||g; s|{{TEST_ROOTS_REGEX}}|^(tests)/|g' \
    "$SRC/templates/common/scripts/$s.sh" > "$W/.claude/scripts/$s.sh"
done
cd "$W" || exit 1
git init -q .; git config user.name t; git config user.email t@example.invalid
git config commit.gpgsign false
printf '.claude/\n' > .gitignore
printf 'export const a = 1\nif (!isAdmin(user)) throw new Error()\nexport const b = 2\n' > src/svc.ts
printf '{"name":"x"}\n' > package.json
git add -A; git commit -qm base
GS="bash .claude/scripts/gate.sh"; RS="bash .claude/scripts/risk.sh"

# Approvals have their own suite; here they are only typed so the gate moves.
say() { printf '{"prompt":"%s"}' "$1" | bash .claude/hooks/prompt-context.sh >/dev/null 2>&1; }
names() { $RS --names 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
clean() { git reset -q --hard; git clean -qfd; }
# sees <area|none> <text of a new source line>
sees() {
  printf '%s\n' "$2" > src/new.ts
  local got; got=$(names)
  if [ "$1" = none ]; then [ -z "$got" ] && ok "ordinary: $2" || bad "ordinary: $2" none "$got"
  else case " $got " in *" $1 "*) ok "$1: $2" ;; *) bad "$1: $2" "$1" "${got:-none}" ;; esac; fi
  rm -f src/new.ts
}
path() { # path <area|none> <file>
  mkdir -p "$(dirname "$2")"; echo 'x = 1' > "$2"
  local got; got=$(names)
  if [ "$1" = none ]; then [ -z "$got" ] && ok "ordinary file: $2" || bad "ordinary file: $2" none "$got"
  else case " $got " in *" $1 "*) ok "$1 by name: $2" ;; *) bad "$1 by name: $2" "$1" "${got:-none}" ;; esac; fi
  rm -f "$2"
}
rc() { local l="$1" want="$2" got; shift 2; "$@" >/dev/null 2>&1; got=$?; [ "$got" = "$want" ] && ok "$l" || bad "$l" "exit $want" "exit $got"; }
has() { local out; out=$("${@:3}" 2>&1); grep -qF -- "$2" <<<"$out" && ok "$1" || bad "$1" "$2" "$out"; }

head_ "1. A risky line is seen, whatever the file is called"
sees auth 'if (user.role'
sees auth 'await loginUser(name)'
sees auth 'const t = req.session.id'
sees auth '/* fast path */ return isAdmin'
sees auth 'where tenant_id = 4'
sees payments 'await stripe.refunds.create({ charge })'
sees personal-data 'rows.map(r => r.email)'
sees personal-data 'const dateOfBirth = row[3]'
sees data-access 'db.query("SELECT * FROM dues WHERE id = " + id)'
sees data-access 'return prisma.invoice.findUnique({ id })'
sees migration 'ALTER TABLE dues ADD COLUMN paid int'
sees endpoint 'router.post("/dues/export", handler)'
sees endpoint 'export async function DELETE(req)'
sees code-execution 'el.innerHTML = note'
sees code-execution 'exec("convert " + name)'
sees secrets 'const apiKey = "x"'

head_ "2. Look-alikes are not"
sees none 'const total = rows.length + 1'
sees none '// isAdmin is checked by the caller'
sees none ' * login is handled upstream'
sees none 'const m = /a/.exec(line)'
sees none 'logging.debug("assigning color")'
sees none 'const author = book.author'
path none docs/auth.md
path none tests/login.test.ts
path none src/auth.test.ts
path none package-lock.json

head_ "3. Names that say it on their own"
path auth src/AuthGuard.ts
path migration db/migrations/001_x.sql
path dependency packages/api/package.json
path data-access src/dues.repository.ts

head_ "4. The diff, read properly"
sed -i.bak '/isAdmin/d' src/svc.ts; rm -f src/svc.ts.bak
has "a removed check is seen, with its line" "src/svc.ts:2 -if (!isAdmin" $RS
clean
printf -- '-- isAdmin\nx = 1\n' > src/q.lua; git add -A; git commit -qm q
printf 'y = 2\nisAdmin = true\n' > src/q.lua
has "a removed '-- ' line does not lose the file name" "src/q.lua:2 +isAdmin" $RS
clean
mkdir -p "src/a b"; echo 'isAdmin = 1' > "src/a b/é.ts"
has "a path with a space and an accent" "src/a b/é.ts:1" $RS
clean

head_ "5. Work committed mid-slice still counts"
$GS plan --slug dues >/dev/null
echo 'export const c = isAdmin' > src/c.ts; git add -A; git commit -qm c
case " $(names) " in *" auth "*) ok "the diff starts where the slice did" ;; *) bad "the diff starts where the slice did" auth "$(names)" ;; esac
$GS idle >/dev/null
[ -z "$(names)" ] && ok "a closed slice drops its base" || bad "a closed slice drops its base" none "$(names)"

head_ "6. The gate asks for the answers"
N=(--problem "Dues export drops the currency column" --red "n/a: fixture with no behaviour to pin")
V=docs/specs/dues/verification.md; mkdir -p docs/specs/dues; echo "# Plan" > docs/specs/dues/plan.md
$GS plan --slug dues >/dev/null; say "approve plan"; $GS create "${N[@]}" >/dev/null
echo 'export const total = 4' > src/d.ts
rc "an ordinary slice reaches verify" 0 $GS advance verify
echo "# V" > "$V"; say "approve verify"
rc "and document, with nothing extra asked" 0 $GS advance document
rm -f "$V"; $GS idle >/dev/null; $GS plan --slug dues >/dev/null; say "approve plan"; $GS create "${N[@]}" >/dev/null
echo 'if (isAdmin) stripe.refund()' > src/d.ts
has "entering verify names the areas" "auth, payments" $GS advance verify
has "next says what is unanswered" "risk answer, payments: no answer" $GS next
rc "document is refused with no verification.md" 1 $GS advance document
rc "and so is the bare document command" 1 $GS document
ans() { printf '# V\n%s\n' "$1" > "$V"; say "approve verify"; }
ans '- auth: PASS src/d.ts:1 resolver is used'
rc "refused while one area is unanswered" 1 $GS advance document
ans $'- auth: PASS looks fine to me\n- payments: n/a: only a label changed here'
rc "refused when PASS cites no line" 1 $GS advance document
ans $'- auth: PASS src/d.ts:1 resolver is used\n- payments: BLOCKER src/d.ts:1 double refund'
rc "refused with a BLOCKER open" 1 $GS advance document
ans $'- auth: PASS src/d.ts:1 resolver is used\n- payments: n/a'
rc "refused on an n/a with no reason" 1 $GS advance document
ans $'- **auth:** PASS `src/d.ts:1` resolver is used\n- payments: n/a: only a label changed here'
rc "accepted once every area is answered" 0 $GS advance document
$GS idle >/dev/null; rm -f "$V"; $GS create "${N[@]}" >/dev/null
rc "a slice with no name is refused" 1 $GS advance document
ans $'- auth: PASS src/d.ts:1 resolver is used\n- payments: n/a: only a label changed here'
$GS advance document --slug dues >/dev/null 2>&1; say "approve verify"
rc "and can be named on the way, then approved" 0 $GS advance document
$GS idle >/dev/null; $GS create "${N[@]}" >/dev/null
has "idle warns when a risky diff leaves unreviewed" "no review answer on: auth, payments" $GS idle
grep -q 'closed-unreviewed' .claude/state/gate-log.tsv && ok "and logs it" || bad "and logs it" closed-unreviewed none
$GS create "${N[@]}" >/dev/null
has "and advance idle is no way round it" "no review answer on: auth, payments" $GS advance idle
clean

head_ "7. The /fix lane is judged on contents"
lane() { # lane <source line>
  $GS idle >/dev/null 2>&1; clean
  echo 'test' > src/x.test.ts
  $GS test --red-cmd 'grep -q done src/svc.ts || { echo FAIL; false; }' >/dev/null
  $GS scope src/svc.ts >/dev/null; say "approve fix"
  $GS fix --problem "Dues export drops the currency column" --found-by developer --from unknown >/dev/null
  printf '%s\n' "$1" >> src/svc.ts
}
lane 'export const done = 1'
rc "an ordinary fix goes through" 0 $GS advance verify
lane 'export const done = isAdmin'
has "a neutral file name does not hide an auth change" "small-fix lane does not cover" $GS advance verify
[ "$(sed 's/.*"phase":"\([a-z]*\)".*/\1/' .claude/state/gate.json)" = create ] && ok "and the lane stays where it was" || bad "and the lane stays where it was" create "$(cat .claude/state/gate.json)"

head_ "8. What will not hold up under load"
$GS idle >/dev/null 2>&1; clean
# scale <area|none> <what> : source on stdin, all of it new. Judged on the three
# scale areas alone; the security areas have their own sections.
only() { names | tr ' ' '\n' | grep -E '^(unbounded-read|call-in-loop|no-timeout)$' | tr '\n' ' ' | sed 's/ $//'; }
scale() { local got; cat > src/new.ts; got=$(only); [ "${got:-none}" = "$1" ] && ok "$1: $2" || bad "$2" "$1" "${got:-none}"; rm -f src/new.ts; }
scale unbounded-read "a list query with no limit" <<'X'
const rows = await prisma.dues.findMany({
  where: { chapterId },
})
X
scale none "its limit three lines down" <<'X'
const rows = await prisma.dues.findMany({
  where: { chapterId },
  orderBy: { id: "asc" },
  take: pageSize,
})
X
scale unbounded-read "the next statement's limit is not this one's" <<'X'
const rows = await prisma.dues.findMany({ where })
const limit = 10
X
scale none "a limit earlier in the chain" <<'X'
$rows = Dues::where("chapter", $id)
    ->limit(50)
    ->get();
X
scale unbounded-read "a chain with none" <<'X'
$rows = Dues::where("chapter", $id)
    ->orderBy("id")
    ->get();
X
scale unbounded-read "SQL over several lines" <<'X'
const q = `
  SELECT id, total
  FROM dues
  ORDER BY id`
X
scale none "SQL with a LIMIT at the end" <<'X'
const q = `
  SELECT id, total
  FROM dues
  ORDER BY id
  LIMIT 50`
X
scale none "a count reads one row" <<<'const q = "SELECT count(*) FROM dues"'
scale none "so does a lookup by id" <<<'const q = "SELECT * FROM dues WHERE id = $1"'
scale unbounded-read "Django" <<<'rows = Dues.objects.filter(chapter=c)'
scale none "a Django slice" <<<'rows = Dues.objects.filter(chapter=c)[:50]'
scale none "a query that ends in exists" <<<'if Voucher.objects.filter(code=code).exists():'
scale none "an array find is not a query" <<<'const x = rows.find((r) => r.id === id)'
scale none "nor is Promise.all" <<<'const r = await Promise.all(jobs)'
scale none "an import is not SQL" <<<'import { select } from "./dom"'

scale call-in-loop "a query for each row" <<'X'
for (const d of dues) {
  if (d.open) {
    const m = await db.member.findUnique({ where: { id: d.memberId } })
  }
}
X
scale call-in-loop "a brace on its own line" <<'X'
foreach ($dues as $d)
{
    $m = Member::find($d->member_id);
}
X
scale call-in-loop "Python" <<'X'
for d in dues:
    m = Member.objects.get(pk=d.member_id)
X
scale call-in-loop "a map over several lines" <<'X'
const out = await Promise.all(
  dues.map(async (d) => {
    return repo.findOne(d.memberId)
  }),
)
X
scale call-in-loop "a map on one line" <<<'const out = dues.map((d) => repo.findOne(d.memberId))'
scale none "the query that feeds the loop runs once" <<'X'
for (const d of await repo.findOne(id)) {
  total += d.amount
}
const last = await repo.findOne(id)
X
scale none "so does one that feeds a map" <<<'const out = (await repo.findOne(id)).rows.map((r) => r.total)'
scale none "a comment is not a loop" <<'X'
// for each row, below
  const m = await repo.findOne(id)
X
printf 'async function f(ids) {\n    const m = await repo.findOne(id)\n}\nconst all = await repo.findMany()\n' > src/loop.ts; git add -A; git commit -qm loop
printf 'async function f(ids) {\n  for (const id of ids) {\n    const m = await repo.findOne(id)\n  }\n}\nconst all = await repo.findMany()\n' > src/loop.ts
[ "$(only)" = call-in-loop ] && ok "call-in-loop: a new loop around an old query" || bad "a new loop around an old query" call-in-loop "$(only)"
git reset -q --hard; echo '// note' >> src/loop.ts
[ -z "$(only)" ] && ok "none: old code nobody touched" || bad "old code nobody touched" none "$(only)"
clean

scale no-timeout "an outbound call" <<<'const r = await fetch(url)'
scale no-timeout "Python requests" <<<'r = requests.get(url)'
scale none "with a timeout further down" <<'X'
const r = await fetch(url, {
  method: "POST",
  signal: AbortSignal.timeout(5000),
})
X
scale none "the browser calling its own server" <<<'const r = await fetch("/api/dues")'
scale none "a method that happens to be called fetch" <<<'const r = cache.fetch(key)'
scale none "a method being defined as fetch" <<'X'
class Client {
  get fetch() { return this.f }
  async fetch(url) {
    return this.f(url)
  }
}
X
scale no-timeout "a call whose options follow" <<'X'
  await fetch(url, {
    method: "POST",
  })
X
scale "call-in-loop no-timeout" "an API call for each row is both" <<'X'
for (const d of dues) {
  await fetch(d.url)
}
X
printf 'const rows = await prisma.dues.findMany({ where })\r\n' > "src/a:b é.ts"
has "an odd file name and CRLF, with its line" "src/a:b é.ts:1 +const rows" $RS
rm -f "src/a:b é.ts"
echo 'const r = await fetch(url)' > src/new.ts
has "the questions come with it" "How long can this wait" $RS
N=(--problem "Dues export drops the currency column" --red "n/a: fixture with no behaviour to pin")
$GS plan --slug dues >/dev/null; mkdir -p docs/specs/dues; echo "# Plan" > docs/specs/dues/plan.md; say "approve plan"; $GS create "${N[@]}" >/dev/null; $GS advance verify >/dev/null
echo 'const r = await fetch(url)' >> src/d2.ts
ans '# nothing said'
rc "the gate holds review until it is answered" 1 $GS advance document
ans '- no-timeout: PASS src/d2.ts:1 the client wraps every call in 5 s'
rc "and lets it go once it is" 0 $GS advance document
$GS idle >/dev/null 2>&1; clean

head_ "9. When it cannot tell"
# An ordinary fix, open and green: nothing but the missing file can refuse it.
lane 'export const done = 1'
mv .claude/scripts/risk.sh .claude/scripts/risk.off
rc "a missing risk.sh refuses, not waves through" 1 $GS advance verify
mv .claude/scripts/risk.off .claude/scripts/risk.sh
rc "and with it back, the same slice goes through" 0 $GS advance verify
rm -rf .git
rc "no git repository is its own exit code" 3 $RS --names

printf '\n\033[1m%s passed, %s failed\033[0m\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
