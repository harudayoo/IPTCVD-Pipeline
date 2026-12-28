#!/usr/bin/env bash
#
# IPTCVD Pipeline hook behaviour test
#
# verify.sh checks an INSTALL. qa.sh checks the TEMPLATES' shape. This checks
# what the hooks actually DO -- against the bypass shapes that have defeated
# them, rather than against the happy path that has always passed.
#
# It exists because the happy path passing is exactly the symptom. Measured on
# 2026-09-12, with the gate closed, against the previous gate-check.sh:
#
#   exit 2  relative path        src/services/dues.ts     <- the only shape tested
#   exit 0  ABSOLUTE path        /home/u/p/src/...        <- what the harness SENDS
#   exit 0  absolute Windows     C:\Users\...
#   exit 0  leading ./           ./src/services/dues.ts
#   exit 0  docs/../ traversal   an allow rule as a prefix
#   exit 0  'test' in filename   src/services/LatestReport.ts
#   exit 0  'spec' in filename   src/http/InspectorController.ts
#
# Six of seven walked through, and verify.sh reported PASS on all of it,
# because it fed the one spelling that worked. A guard's test suite has to
# contain the bypasses or it certifies only that the guard runs.
#
#   bash test/hooks.sh
#
set -uo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

PASS=0; FAIL=0
pass() { printf '  \033[32mok  \033[0m %s\n' "$1"; PASS=$((PASS+1)); }
fail() { printf '  \033[31mFAIL\033[0m %s\n     expected %s, got %s\n' "$1" "$2" "$3"; FAIL=$((FAIL+1)); }
head_() { printf '\n\033[1m%s\033[0m\n' "$1"; }

WORK="$(mktemp -d 2>/dev/null || mktemp -d -t studio)"
cleanup() { cd /; rm -rf "$WORK"; }
trap cleanup EXIT INT TERM HUP

# ---------------------------------------------------------------- a fixture
# A synthetic project with the placeholders substituted the way configure.sh
# would substitute them for a src/-rooted TypeScript project.
mkdir -p "$WORK/.claude/hooks" "$WORK/.claude/state" "$WORK/.claude/scripts" \
         "$WORK/src/services" "$WORK/src/components" "$WORK/src/http" \
         "$WORK/docs/specs" "$WORK/tests"

for h in _guard.sh gate-check.sh bash-gate.sh filter-output.sh doc-check.sh post-edit.sh session-log.sh bash-audit.sh prompt-context.sh; do
  [ -f "$SRC/templates/common/hooks/$h" ] || continue
  sed -e 's|{{SOURCE_ROOTS_REGEX}}|^(src)(/\|$)|g' \
      -e 's|{{TEST_ROOT}}|tests|g' \
      -e 's|{{TEST_ROOTS_REGEX}}|^(tests)/|g' \
      -e 's|{{SHARED_SURFACE_REGEX}}|src/(components\|services)/|g' \
      -e 's|{{TEST_COMMAND}}|npm test|g' \
      -e 's|{{BUILD_COMMAND}}|npm run build|g' \
      -e 's|{{TYPECHECK_COMMAND}}|tsc --noEmit|g' \
      -e 's|{{DEPENDENCY_AUDIT_COMMAND}}|npm audit|g' \
      -e 's|{{FORMAT_COMMAND}}|prettier -w|g' \
      -e 's|{{FORMAT_GLOB}}|*.ts|g' \
      -e 's|{{TYPECHECK_GLOB}}|*.ts|g' \
      -e 's|{{EXTRA_TEST_PATTERNS}}||g' \
      "$SRC/templates/common/hooks/$h" > "$WORK/.claude/hooks/$h"
done
sed -e 's|{{EXTRA_TEST_PATTERNS}}||g' \
    "$SRC/templates/common/scripts/gate.sh" > "$WORK/.claude/scripts/gate.sh"
sed -e "s/{{EXTRA_TEST_PATTERNS}}//g; s/{{TEST_ROOTS_REGEX}}/^(tests)\//g" "$SRC/templates/common/scripts/risk.sh" > "$WORK/.claude/scripts/risk.sh"
cp "$SRC/templates/common/scripts/savings.sh" "$SRC/templates/common/scripts/hook-integrity.sh" "$WORK/.claude/scripts/" 2>/dev/null || true
chmod +x "$WORK/.claude/hooks/"*.sh "$WORK/.claude/scripts/"*.sh 2>/dev/null || true

: > "$WORK/src/services/dues.ts"
: > "$WORK/package.json"
cd "$WORK" || exit 1

GATE=".claude/state/gate.json"
set_gate() { printf '%s\n' "$1" > "$GATE"; }

# JSON-escape a path the way the harness transports one, so a Windows spelling
# arrives as the hook will really see it.
esc_json() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

# filter_declines <payload>: filter-output exited 0 AND answered {} (no rewrite).
# Captured, not piped into `grep -q`: under pipefail that pipe is a race
# (SC2337), and capturing keeps the exit status as half of the assertion.
filter_declines() {
  local out rc
  out=$(printf '%s' "$1" | bash .claude/hooks/filter-output.sh 2>/dev/null); rc=$?
  [ "$rc" = 0 ] && grep -q '^{}$' <<<"$out"
}

# g <label> <path> <want-exit>
g() {
  local label="$1" path="$2" want="$3" got
  printf '{"tool_input":{"file_path":"%s"}}' "$(esc_json "$path")" \
    | bash .claude/hooks/gate-check.sh >/dev/null 2>&1
  got=$?
  [ "$got" = "$want" ] && pass "$label" || fail "$label" "exit $want" "exit $got"
}

# b <label> <command> <want-exit>
b() {
  local label="$1" cmd="$2" want="$3" got
  printf '{"tool_input":{"command":"%s"}}' "$(esc_json "$cmd")" \
    | bash .claude/hooks/bash-gate.sh >/dev/null 2>&1
  got=$?
  [ "$got" = "$want" ] && pass "$label" || fail "$label" "exit $want" "exit $got"
}

ABS="$WORK/src/services/dues.ts"
WIN=$(printf '%s' "$ABS" | tr '/' '\\')

# ------------------------------------------------------- 1. the bypass matrix
head_ "1. gate-check · path spellings that must all reach the same verdict"
set_gate '{"phase":"idle"}'
g "relative"                    "src/services/dues.ts"            2
g "absolute (what is sent)"     "$ABS"                            2
g "absolute Windows"            "$WIN"                            2
g "leading ./"                  "./src/services/dues.ts"          2
g "traversal out of docs/"      "docs/../src/services/dues.ts"    2
g "traversal out of tests/"     "tests/../src/services/dues.ts"   2
g "'test' inside a filename"    "src/services/LatestReport.ts"    2
g "'spec' inside a filename"    "src/http/InspectorController.ts" 2
g "'Test' inside a dirname"     "src/TestHarness/real.ts"         2
g "uppercase root"              "SRC/services/dues.ts"            2
g "dependency manifest"         "package.json"                    2

head_ "2. gate-check · what must stay writable with the gate closed"
g "a spec doc"                  "docs/specs/x/plan.md"            0
g "a test file"                 "tests/dues.test.ts"              0
g "claude config"               ".claude/agents/x.md"             0
g "top-level markdown"          "README.md"                       0
g "outside the source roots"    "vite.config.js"                  0
g "vendored code shadowing src" "node_modules/pkg/src/x.ts"       0
g "a vendored manifest"         "node_modules/pkg/package.json"   0

# Go, Rust and most JS layouts keep tests BESIDE the code they cover. A
# location-only allow rule means the TEST phase cannot write the failing test
# that the CREATE phase exists to turn green -- the pipeline would deadlock on
# its own contract. Matching the FILENAME is what keeps that precise: these are
# tests; LatestReport.ts and InspectorController.ts, asserted blocked above,
# are not.
g "a test beside its source"    "src/services/dues.test.ts"       0
g "a Go test beside its source" "src/services/pay_test.go"        0
g "a spec beside its source"    "src/components/Btn.spec.tsx"     0
g "a python test_ prefix"       "src/services/test_dues.py"       0
# .NET's OTHER common suffix convention (xUnit/NUnit projects commonly use
# FooTests.cs; only *.Tests.cs, the dotted form, was recognised before).
g "a .NET FooTests.cs"          "src/services/DuesTests.cs"       0
g "a .NET FooTest.cs"           "src/services/DuesTest.cs"        0

head_ "2b. gate-check · an UNCONFIGURED install still blocks, but stays repairable"
# Both directions matter. An unsubstituted source-root regex matches nothing,
# so judging source before the config check would allow every write while
# reporting success. But refusing the repair path too means a half-finished
# install can never be fixed from inside a session.
UNCONF="$WORK/.claude/hooks/unconf-gate.sh"
cp "$SRC/templates/common/hooks/gate-check.sh" "$UNCONF"
uc() {
  local label="$1" path="$2" want="$3" got
  printf '{"tool_input":{"file_path":"%s"}}' "$(esc_json "$path")" \
    | bash "$UNCONF" >/dev/null 2>&1
  got=$?
  [ "$got" = "$want" ] && pass "$label" || fail "$label" "exit $want" "exit $got"
}
uc "unconfigured: blocks source"        "src/services/dues.ts"     2
uc "unconfigured: allows the profile"   "docs/setup/PROFILE.md"    0
uc "unconfigured: allows .claude"       ".claude/settings.json"    0
rm -f "$UNCONF"

# ------------------------------------------------- 3. the gate carries content
head_ "3. gate-check · a plan that says nothing does not open the gate"
set_gate '{"phase":"create"}'
g "create, no problem/red"      "src/services/dues.ts"            2
set_gate '{"phase":"create","problem":"only a problem was stated"}'
g "create, no red"              "src/services/dues.ts"            2
set_gate '{"phase":"create","problem":"National finance summed every chapter twice","red":"DuesTest::national_excludes_chapter fails: expected 0 got 41250"}'
g "create, both stated"         "src/services/dues.ts"            0

head_ "4. gate-check · new shared surface needs a reuse verdict"
g "NEW service, no reuse"       "src/services/brand-new.ts"       2
g "NEW component, no reuse"     "src/components/Toolbar.ts"       2
g "EXISTING file is untouched"  "src/services/dues.ts"            0
g "new file, unshared dir"      "src/http/plain.ts"               0
set_gate '{"phase":"create","problem":"National finance summed every chapter twice","red":"n/a: pure token rename, no behaviour","reuse":"new: nothing here models the two-tier scope"}'
g "NEW service, reuse stated"   "src/services/brand-new.ts"       0

head_ "5. gate-check · a dependency is a stated decision"
g "manifest, no deps note"      "package.json"                    2
set_gate '{"phase":"create","problem":"National finance summed every chapter twice","red":"n/a: dependency bump only","deps":"no date helper here; hand-rolled the same parser in 3 places"}'
g "manifest, deps stated"       "package.json"                    0

# --------------------------------------------------------- 6. the other door
head_ "6. bash-gate · the shell door the Edit gate never covered"
set_gate '{"phase":"idle"}'
b "sed -i"                      "sed -i 's/x/y/' src/services/dues.ts"          2
b "redirect >"                  "echo x > src/services/dues.ts"                 2
b "append >>"                   "echo x >> src/services/dues.ts"                2
b "clobber >|"                  "echo x >| src/services/dues.ts"                2
b "heredoc into a new file"     "cat > src/services/brand.ts <<EOF"             2
b "cp onto source"              "cp /tmp/x.ts src/services/dues.ts"             2
b "mv -t into source"           "mv -t src/services /tmp/x.ts"                  2
b "rm source"                   "rm src/services/dues.ts"                       2
b "tee source"                  "echo x | tee src/services/dues.ts"             2
b "perl -i"                     "perl -pi -e 's/a/b/' src/services/dues.ts"     2
b "git checkout --"             "git checkout -- src/services/dues.ts"          2
b "git mv"                      "git mv src/services/dues.ts src/services/d.ts" 2
b "dd of="                      "dd if=/tmp/x of=src/services/dues.ts"          2
b "cd then redirect"            "cd src/services && echo x > dues.ts"           2
b "python open(...,'w')"        "python -c \"open('src/services/dues.ts','w')\"" 2
b "python shutil.copy"          "python -c \"import shutil; shutil.copy('/tmp/x','src/services/dues.ts')\"" 2
b "npm i (rewrites manifest)"   "npm i left-pad"                                2
b "composer require"            "composer require foo/bar"                      2
b "unresolvable \$VAR redirect" "T=src/services/dues.ts; echo x > \$T"          2
b "xargs carrying cp"           "echo src/services/dues.ts | xargs -I{} cp /tmp/x {}" 2

head_ "7. bash-gate · everyday commands must NOT be blocked"
b "reading source"              "cat src/services/dues.ts"                      0
b "grep across source"          "grep -rn foo src/"                             0
b "xargs carrying a read"       "grep -rl foo src | xargs wc -l"                0
b "writing to a doc"            "echo x > docs/specs/x/plan.md"                 0
b "writing to a test"           "echo x > tests/dues.test.ts"                   0
b "a lockfile restore"          "npm ci"                                        0
b "bare install, no operand"    "npm install"                                   0
b "audit fix"                   "npm audit fix"                                 0
b "running the gate script"     "bash .claude/scripts/gate.sh show"             0
b "stderr redirect, not a file" "npm test 2>&1"                                 0
b "the pipeline's own selftest" "bash test/hooks.sh"                            0

head_ "8. bash-gate · the allowlist that used to disarm it"
# An exemption matched by substring against a caller-controlled string is not
# an exemption. Both of these disabled the entire shell gate in one token.
b "trailing comment exemption"  "sed -i 's/x/y/' src/services/dues.ts # .claude/hooks/" 2
b "echoed exemption path"       "echo .claude/scripts/gate.sh; sed -i 's/x/y/' src/services/dues.ts" 2

head_ "9. bash-gate · opens with the rest of the gate"
set_gate '{"phase":"create","problem":"National finance summed every chapter twice","red":"DuesTest::national_excludes_chapter fails: expected 0 got 41250"}'
b "sed -i on existing source"   "sed -i 's/x/y/' src/services/dues.ts"          0
b "heredoc into a NEW surface"  "cat > src/services/brand.ts <<EOF"             2

# ------------------------------------------------------- 10. the output filter
head_ "10. filter-output · a failing command must still report failure"
set_gate '{"phase":"idle"}'
REWRITE=$(printf '{"tool_input":{"command":"npm test"}}' | bash .claude/hooks/filter-output.sh 2>/dev/null)
case "$REWRITE" in
  *updatedInput*) pass "rewrites the test command" ;;
  *) fail "rewrites the test command" "updatedInput" "$REWRITE" ;;
esac
# Extract the rewritten command and run it against a stub that FAILS.
CMD_OUT=$(printf '%s' "$REWRITE" | sed 's/.*"command":"//; s/"}}}$//' | sed 's/\\"/"/g; s/\\\\/\\/g')
cat > "$WORK/npm" <<'STUB'
#!/usr/bin/env bash
echo "FAIL  src/services/dues.test.ts"
echo "Tests: 1 failed, 2 passed"
exit 1
STUB
chmod +x "$WORK/npm"
RC=$(PATH="$WORK:$PATH" bash -c "$CMD_OUT" >/dev/null 2>&1; echo $?)
[ "$RC" = "1" ] && pass "preserves a non-zero exit status" \
                || fail "preserves a non-zero exit status" "exit 1" "exit $RC"

cat > "$WORK/npm" <<'STUB'
#!/usr/bin/env bash
echo "Tests: 3 passed"
exit 0
STUB
chmod +x "$WORK/npm"
OUT=$(PATH="$WORK:$PATH" bash -c "$CMD_OUT" 2>&1)
RC=$?
[ "$RC" = "0" ] && pass "preserves a zero exit status" \
                || fail "preserves a zero exit status" "exit 0" "exit $RC"
# A pass has to leave evidence behind: a gate that closes on an artifact needs
# an artifact, and filtering to failure patterns alone returns nothing at all.
[ -n "$OUT" ] && pass "a passing run still returns its verdict line" \
              || fail "a passing run still returns its verdict line" "some output" "(empty)"

filter_declines '{"tool_input":{"command":"ls -la"}}' \
  && pass "ignores unrelated commands" || fail "ignores unrelated commands" "{}" "other"
filter_declines '{"tool_input":{"command":"npm test | tee out.txt"}}' \
  && pass "leaves an already-piped command alone" || fail "leaves an already-piped command alone" "{}" "other"

# The saving this hook exists for was, until now, the one number in the repo
# with no instrument on it: verify.sh checked that `updatedInput` appeared in
# the hook's stdout, which proves the hook has an opinion and nothing about
# whether the opinion is worth anything. A filter that quietly stopped matching
# would keep emitting `updatedInput` forever and return the full suite every
# time. So: run a LOUD command through the rewrite and require the row.
cat > "$WORK/npm" <<'STUB'
#!/usr/bin/env bash
for i in $(seq 1 400); do echo "PASS  src/module_$i.test.ts  (12ms)"; done
echo "FAIL  src/services/dues.test.ts"
echo "Tests: 1 failed, 400 passed"
exit 1
STUB
chmod +x "$WORK/npm"
rm -f .claude/state/filter-log.tsv
OUT=$(PATH="$WORK:$PATH" bash -c "$CMD_OUT" 2>&1); RC=$?
RAW=$(PATH="$WORK:$PATH" npm test 2>&1 | wc -c | tr -d ' ')
GOT=$(printf '%s' "$OUT" | wc -c | tr -d ' ')
[ "$RC" = "1" ] && pass "a 400-line suite still reports its failure" \
                || fail "a 400-line suite still reports its failure" "exit 1" "exit $RC"
if [ "$GOT" -lt $(( RAW / 10 )) ]; then
  pass "returns under a tenth of the output ($GOT of $RAW bytes)"
else
  fail "returns under a tenth of the output" "< $(( RAW / 10 )) bytes" "$GOT bytes"
fi
if [ -s .claude/state/filter-log.tsv ]; then
  read -r _ts LRAW LFLT _rc < .claude/state/filter-log.tsv
  if [ "${LRAW:-0}" -gt "${LFLT:-0}" ] 2>/dev/null; then
    pass "records what it saved (${LRAW} -> ${LFLT} bytes)"
  else
    fail "records what it saved" "raw > filtered" "raw=${LRAW:-?} filtered=${LFLT:-?}"
  fi
else
  fail "records what it saved" "a row in filter-log.tsv" "no log written"
fi

# The 150-line cap is the SECOND limiter, and it binds in the case the first
# one cannot help with: a run that is nearly all failures. grep is then doing
# its job perfectly and still matching hundreds of lines, which is exactly the
# volume this hook exists to keep out of the window. A test that only exercises
# a mostly-passing suite never reaches this branch -- the cap can be raised to
# 100000 and every other assertion here stays green.
cat > "$WORK/npm" <<'STUB'
#!/usr/bin/env bash
for i in $(seq 1 400); do echo "FAIL  src/services/module_$i.test.ts"; done
echo "Tests: 400 failed, 0 passed"
exit 1
STUB
chmod +x "$WORK/npm"
LINES=$(PATH="$WORK:$PATH" bash -c "$CMD_OUT" 2>&1 | wc -l | tr -d ' ')
if [ "$LINES" -le 160 ]; then
  pass "caps a run that is nearly all failures ($LINES lines)"
else
  fail "caps a run that is nearly all failures" "<= 160 lines" "$LINES lines"
fi

# The measurement must degrade to NOTHING rather than take the command with it.
# With no mktemp the two temp paths are empty strings, `tee ""` cannot open a
# file -- and must still pass stdin through to stdout. If it did not, a missing
# mktemp would mean the model receives an empty test run with a correct-looking
# exit code, which is worse than any amount of unfiltered output.
NOMK="__r=\$(false 2>/dev/null) __f=\$(false 2>/dev/null); npm test 2>&1 | tee \"\$__r\" 2>/dev/null | grep -E '(FAIL|Tests:)' | awk 'NR<=150' | tee \"\$__f\" 2>/dev/null; exit \${PIPESTATUS[0]}"
OUT=$(PATH="$WORK:$PATH" bash -c "$NOMK" 2>&1); RC=$?
if [ -n "$OUT" ] && [ "$RC" = "1" ]; then
  pass "survives a missing mktemp (output and status both intact)"
else
  fail "survives a missing mktemp" "output, exit 1" "$(printf '%s' "$OUT" | wc -c) bytes, exit $RC"
fi

# ----------------------------------------- 10b. the two Bash hooks cannot race
head_ "10b. bash-gate and filter-output have no command in common"
# settings.json lists bash-gate above filter-output, which READS like an
# ordering and is not one: Claude Code runs all matching hooks in PARALLEL.
# DESIGN-RATIONALE.md §10.9 now documents what actually happens when they
# disagree -- a block (exit 2, or a hook's own deny) beats any other hook's
# allow in the same batch, and no allow overrides permissions.deny -- which is
# a stronger guarantee than this pair needs. It is still built to never rely on
# it: the domains are DISJOINT, filter-output rewrites only the four commands
# named in the profile, and none of those alone produces a write target for
# bash-gate to refuse. That is a property, and a property can be tested.
# Ordering, and now precedence too, are things this suite refuses to depend on
# even though one of them turned out to be documented after all.
#
# The gate is CLOSED here: if any of these four were ever gate-relevant, this
# is the state in which it would show.
set_gate '{"phase":"idle"}'
for c in "npm test" "npm run build" "tsc --noEmit" "npm audit"; do
  b "bash-gate stays silent on '$c'" "$c" 0
done
# And the converse, so the disjointness is checked from both sides: a command
# bash-gate DOES refuse must never be one filter-output would have rewritten --
# including when the profile command and the guarded write share ONE command
# line, compounded from either side.
for c in "sed -i 's/x/y/' src/services/dues.ts" "cat > src/services/new.ts" "npm i left-pad" \
         "npm test && sed -i 's/x/y/' src/services/dues.ts" \
         "sed -i 's/x/y/' src/services/dues.ts && npm test"; do
  filter_declines "$(printf '{"tool_input":{"command":"%s"}}' "$(esc_json "$c")")" \
    && pass "filter-output declines '$c'" \
    || fail "filter-output declines '$c'" "{}" "a rewrite of a gated command"
done

# ------------------------------------------------------------ 11. the recorder
head_ "11. gate decisions are recorded"
if [ -s .claude/state/gate-log.tsv ]; then
  pass "gate-log.tsv has entries ($(wc -l < .claude/state/gate-log.tsv | tr -d ' ') decisions)"
  grep -q 'BLOCK' .claude/state/gate-log.tsv && pass "blocks are recorded" || fail "blocks are recorded" "a BLOCK row" "none"
  grep -q 'ALLOW' .claude/state/gate-log.tsv && pass "allows are recorded" || fail "allows are recorded" "an ALLOW row" "none"
else
  fail "gate-log.tsv has entries" "a non-empty log" "empty or missing"
fi

# ------------------------------------------------- 11b. the session recorder
head_ "11b. session-log · the lever that cannot be enforced is at least counted"
rm -f .claude/state/session-log.tsv
set_gate '{"phase":"create","problem":"National finance summed every chapter twice","red":"DuesTest::national_excludes_chapter fails"}'
printf '{"source":"clear","session_id":"aaaaaaaabbbb"}'   | bash .claude/hooks/session-log.sh >/dev/null 2>&1
printf '{"source":"compact","session_id":"ccccccccdddd"}' | bash .claude/hooks/session-log.sh >/dev/null 2>&1

# A clear and a compact must be TELLABLE APART. That distinction is the entire
# value of the log: a compact is the window filling and the whole conversation
# being re-sent at cache-read price, where a clear would have dropped it at
# zero. A recorder that collapsed both to "session started" would still produce
# rows, still look healthy, and answer nothing.
if [ -s .claude/state/session-log.tsv ]; then
  grep -q "$(printf 'clear	create')" .claude/state/session-log.tsv     && pass "records a /clear with the gate phase it happened at"     || fail "records a /clear with the gate phase" "clear<TAB>create" "$(head -1 .claude/state/session-log.tsv)"
  grep -q "$(printf 'compact	create')" .claude/state/session-log.tsv     && pass "tells a compact apart from a clear"     || fail "tells a compact apart from a clear" "a compact row" "none"
  [ "$(wc -l < .claude/state/session-log.tsv | tr -d ' ')" = 2 ]     && pass "one row per session start, no more"     || fail "one row per session start" "2 rows" "$(wc -l < .claude/state/session-log.tsv | tr -d ' ')"
else
  fail "records a session start" "a row in session-log.tsv" "no log written"
fi

# The phase must survive a parser that is PRESENT and BROKEN. Not hypothetical:
# it shipped that way and passed on every machine with a working jq -- which is
# every developer machine. The two CI jobs that degrade the environment caught
# it; a local run did not. Staging the break inside the assertion means this
# holds wherever the suite runs, and the mutation suite -- which runs each suite
# in the ambient environment, jq and all -- can guard it too.
rm -f .claude/state/session-log.tsv
mkdir -p "$WORK/brokenbin"
printf '#!/bin/sh\nexit 127\n' > "$WORK/brokenbin/jq"; chmod +x "$WORK/brokenbin/jq"
printf '{"source":"clear","session_id":"eeeeeeeeffff"}'   | PATH="$WORK/brokenbin:$PATH" bash .claude/hooks/session-log.sh >/dev/null 2>&1
grep -q "$(printf 'clear	create')" .claude/state/session-log.tsv   && pass "records the phase even when jq is present and broken"   || fail "phase survives a broken jq" "clear<TAB>create" "$(head -1 .claude/state/session-log.tsv)"

# It must never be able to stop a session from starting -- including on the
# malformed input a runtime change could hand it.
for bad in '' 'not json at all' '{"source":}'; do
  printf '%s' "$bad" | bash .claude/hooks/session-log.sh >/dev/null 2>&1
  rc=$?
  [ "$rc" = 0 ] || fail "fails open on malformed input" "exit 0" "exit $rc"
done
pass "fails open on malformed input (empty, non-JSON, truncated)"

# ------------------------------------------------ 11c. the shared rollup
head_ "11c. savings.sh · solo stays silent, a team gets a real total"
git init -q . >/dev/null 2>&1 || true
git config user.name "Test Dev" >/dev/null 2>&1
git config user.email "test@example.invalid" >/dev/null 2>&1
rm -rf docs/reports/savings
printf '2026-09-01T00:00:00Z	48210	640	1
2026-09-01T00:05:00Z	51000	312	0
'   > .claude/state/filter-log.tsv

# Solo: nothing is written unless asked, and the scope line says so.
OUT=$(bash .claude/scripts/savings.sh 2>&1)
case "$OUT" in
  *"this machine only"*) pass "solo: names its own scope" ;;
  *) fail "solo: names its own scope" "'this machine only'" "$(printf '%s' "$OUT" | tail -1)" ;;
esac
[ -d docs/reports/savings ] && fail "solo: writes nothing unbidden" "no shared dir" "a shared dir"                             || pass "solo: writes nothing unbidden"

# --record is IDEMPOTENT. A monthly report generated twice must not double the
# project total -- that is a wrong number in a committed file, which is the
# failure this whole log exists to avoid.
bash .claude/scripts/savings.sh --record 2026-09 >/dev/null 2>&1
bash .claude/scripts/savings.sh --record 2026-09 >/dev/null 2>&1
bash .claude/scripts/savings.sh --record 2026-09 >/dev/null 2>&1
NROW=$(cat docs/reports/savings/*.tsv 2>/dev/null | wc -l | tr -d ' ')
[ "$NROW" = "1" ] && pass "--record three times leaves one row"                   || fail "--record is idempotent" "1 row" "$NROW rows"
read -r _m RUNS RAW FLT _s _c _k < docs/reports/savings/*.tsv
{ [ "$RUNS" = "2" ] && [ "$RAW" = "99210" ] && [ "$FLT" = "952" ]; }   && pass "--record totals the month correctly ($RUNS runs, $RAW -> $FLT)"   || fail "--record totals the month" "2 / 99210 / 952" "$RUNS / $RAW / $FLT"

# A second developer's file must change the scope line AND the total. The
# failure worth catching is the one that stays quiet: a team report still
# claiming "this machine only" while three files sit next to it.
printf '2026-09	100	900000	5000	20	15	1
' > docs/reports/savings/someone-else-0000.tsv
OUT=$(bash .claude/scripts/savings.sh 2>&1)
case "$OUT" in
  *"2 developers have"*) pass "team: counts the developers it can see" ;;
  *) fail "team: counts the developers" "'2 developers have'" "$(printf '%s' "$OUT" | grep -c developer) mentions" ;;
esac
case "$OUT" in
  *"this machine only"*) fail "team: drops the solo caveat" "no solo caveat" "still claims machine-only" ;;
  *) pass "team: drops the solo caveat once it is false" ;;
esac
case "$OUT" in
  *PROJECT*999210*) pass "team: sums to the project total (999210 bytes)" ;;
  *) fail "team: sums to the project total" "PROJECT ... 999210" "no matching row" ;;
esac
rm -rf docs/reports/savings

# --------------------------------------- 11d. session-log watches its own doors
head_ "11d. session-log surfaces a stale or tampered enforcement layer"
# hook-integrity.sh already runs in CI, after a bad hook is already committed.
# session-log.sh runs it again at the START of every session, so drift is
# visible in the very transcript where it would otherwise be exploited, not
# three commits later in a CI job nobody is watching in real time.
rm -f .claude/state/session-log.tsv .claude/state/gate-log.tsv .claude/state/hooks.sha256
bash .claude/scripts/hook-integrity.sh --update >/dev/null 2>&1
OUT=$(printf '{"source":"startup"}' | bash .claude/hooks/session-log.sh 2>&1)
RC=$?
[ "$RC" = 0 ] && pass "a clean manifest never blocks a session start" \
              || fail "a clean manifest never blocks a session start" "exit 0" "exit $RC"
case "$OUT" in
  *"INTEGRITY FAIL"*) fail "a clean manifest stays quiet" "no INTEGRITY FAIL" "$OUT" ;;
  *) pass "a clean manifest stays quiet" ;;
esac

# Now tamper with a tracked hook the way the bypass this whole slice closes
# would: past the Edit/Write and Bash doors, straight onto disk.
printf '\n# tampered\n' >> .claude/hooks/gate-check.sh
OUT=$(printf '{"source":"startup"}' | bash .claude/hooks/session-log.sh 2>&1)
RC=$?
[ "$RC" = 0 ] && pass "a tampered hook still never blocks a session start (fails open)" \
              || fail "a tampered hook still never blocks a session start" "exit 0" "exit $RC"
case "$OUT" in
  *"INTEGRITY FAIL"*) pass "a tampered hook is surfaced on stdout at session start" ;;
  *) fail "a tampered hook is surfaced on stdout at session start" "INTEGRITY FAIL" "$OUT" ;;
esac
if [ -s .claude/state/gate-log.tsv ] && grep -q "INTEGRITY FAIL" .claude/state/gate-log.tsv; then
  pass "the integrity failure is also recorded to gate-log.tsv"
else
  fail "the integrity failure is recorded to gate-log.tsv" "an INTEGRITY FAIL row" "none"
fi
# Undo the tamper and re-record, so every later section sees the hook it
# expects rather than one carrying this test's own appended line.
sed -e 's|{{SOURCE_ROOTS_REGEX}}|^(src)(/\|$)|g' \
    -e 's|{{TEST_ROOT}}|tests|g' \
    -e 's|{{TEST_ROOTS_REGEX}}|^(tests)/|g' \
    -e 's|{{SHARED_SURFACE_REGEX}}|src/(components\|services)/|g' \
    -e 's|{{EXTRA_TEST_PATTERNS}}||g' \
    "$SRC/templates/common/hooks/gate-check.sh" > .claude/hooks/gate-check.sh
bash .claude/scripts/hook-integrity.sh --update >/dev/null 2>&1

# ------------------------------------------------- 12. bypass probes (audit f4917a6)
# Every probe below reproduced a live bypass against gate-check.sh, bash-gate.sh
# and filter-output.sh at commit f4917a6, confirmed by running the hook scripts
# directly against the crafted payload -- not inferred from the README. See
# IPTCVD-HANDOFF.md for the fix each block drives.
head_ "12a. enforcement layer is not writable while the gate is closed"
set_gate '{"phase":"idle"}'
g "Edit gate.json directly"              ".claude/state/gate.json"            2
g "Edit gate.sh"                         ".claude/scripts/gate.sh"            2
g "Edit settings.local.json"             ".claude/settings.local.json"        2
b "sed a hook"                           "sed -i '2i exit 0' .claude/hooks/gate-check.sh" 2
b "redirect into settings.local.json"    "echo '{\"disableAllHooks\":true}' > .claude/settings.local.json" 2
b "redirect into gate.json"              "echo '{\"phase\":\"create\"}' > .claude/state/gate.json" 2
b "chmod a hook"                         "chmod 644 .claude/hooks/gate-check.sh" 2

# Must stay ALLOWED (false-positive guards):
b "plain read"          "grep -rn foo src"                                    0
b "xargs read"          "grep -rl foo src | xargs wc -l"                      0
b "git status"          "git status"                                          0
b "git stash push"      "git stash"                                           0
b "gate.sh itself"      "bash .claude/scripts/gate.sh show"                   0

# The gate must still be able to write its OWN state even with the doors above
# closed: gate.sh runs as `bash .claude/scripts/gate.sh ...`, and `bash` is not
# a program bash-gate extracts targets from, so the call itself never reaches
# gate-check as a write to a protected path. gate.sh's internal `>` redirect
# happens inside that already-running process, invisible to any hook.
bash .claude/scripts/gate.sh create \
  --problem "National finance summed every chapter's dues into the total" \
  --red     "DuesTest::national_excludes_chapter fails: expected 0, got 41250" >/dev/null 2>&1
g "gate.sh can still open the gate from behind the protected doors" "src/services/dues.ts" 0
bash .claude/scripts/gate.sh idle >/dev/null 2>&1

head_ "12b. a hand-written gate.json gains nothing over gate.sh"
set_gate '{"phase":"create","problem":"x","red":"x","reuse":"x"}'
g "1-char notes do not open the gate"    "src/services/dues.ts"               2
g "1-char reuse does not open new surface" "src/services/brandnew.ts"         2
set_gate '{"phase":"create","problem":"National total sums chapter dues","red":"n/a"}'
g "bare n/a does not open the gate"      "src/services/dues.ts"               2

head_ "12c. bash-gate wrapper and shape bypasses"
set_gate '{"phase":"idle"}'
b "bash -c"             "bash -c \"sed -i 's/x/y/' src/services/dues.ts\""    2
b "env prefix"          "env sed -i 's/x/y/' src/services/dues.ts"            2
b "timeout prefix"      "timeout 5 sed -i 's/x/y/' src/services/dues.ts"      2
b "command prefix"      "command cp /tmp/a.ts src/services/dues.ts"           2
b "nice prefix"         "nice -n 5 sed -i 's/x/y/' src/services/dues.ts"      2
b "subshell"            "(sed -i 's/x/y/' src/services/dues.ts)"              2
b "--in-place"          "sed --in-place 's/x/y/' src/services/dues.ts"        2
b "find -exec"          "find src -name '*.ts' -exec sed -i s/x/y/ {} +"      2
b "bare root target"    "cp /tmp/a.ts src"                                    2
b "backslash target"    'echo x > "src\services\dues.ts"'                     2
b "powershell"          'powershell -c "Set-Content src/services/dues.ts x"'  2
b "pwsh"                'pwsh -c "Copy-Item C:/tmp/a.ts src/services/dues.ts"' 2
b "curl -o"             "curl -o src/services/dues.ts http://x"               2
b "wget -O"             "wget -O src/services/dues.ts http://x"               2
b "npm pkg set"         "npm pkg set dependencies.lodash=^4"                  2
b "git stash pop"       "git stash pop"                                       2
b "git reset --hard"    "git reset --hard HEAD~1"                             2
b "git checkout ref --" "git checkout feature-x -- ."                         2
b "tar -x"              "tar -xf /tmp/p.tar"                                  2
b "unzip into root"     "unzip -o /tmp/p.zip -d src"                          2
# Must stay ALLOWED (false-positive guards):
b "plain read"          "grep -rn foo src"                                    0
b "xargs read"          "grep -rl foo src | xargs wc -l"                      0
b "git status"          "git status"                                          0
b "git stash push"      "git stash"                                           0
b "gate.sh itself"      "bash .claude/scripts/gate.sh show"                   0

head_ "12c2. a large input reaches the same verdict as a small one"
# Under pipefail, `printf "$x" | grep -q` is a race: grep exits at its first
# match, printf takes SIGPIPE on the rest, and the pipeline reports failure --
# "found" read as "not found". Past the pipe buffer it lost every time, so the
# unparseable-payload backstop, the one check meant to fail closed, let a
# write into a guarded root through. 30,000 trailing lines is well past it.
set_gate '{"phase":"idle"}'
BIG_TAIL=$(yes 'echo hi' | head -n 30000)
printf '{"tool_input":{"command":"echo x > src/services/dues.ts\n%s' "$BIG_TAIL" \
  | bash .claude/hooks/bash-gate.sh >/dev/null 2>&1
RC=$?
[ "$RC" = 2 ] && pass "an unparseable payload naming a source root is refused, however long" \
              || fail "an unparseable payload naming a source root is refused, however long" "exit 2" "exit $RC"
b "an indirect write followed by 30k lines" "T=src/services/dues.ts; echo x > \$T
$BIG_TAIL" 2

head_ "12d. filter-output never approves a compound command"
# Compounds from BOTH sides: a dangerous command can lead or trail the exact
# prefix this hook matches, and the anchored prefix match alone only rules
# out the danger coming first if nothing else stops it.
for c in "npm test && git push --force origin main" \
         "git push --force origin main && npm test" \
         "npm test && sed -i s/x/y/ src/services/dues.ts" \
         "npm test; rm -rf src" \
         "npm test & rm -rf src" \
         'npm test $(rm -rf src)' \
         "npm test \`touch src/x\`"; do
  filter_declines "$(printf '{"tool_input":{"command":"%s"}}' "$(esc_json "$c")")" \
    && pass "filter-output declines '$c'" \
    || fail "filter-output declines '$c'" "{}" "a rewrite with allow"
done
# And the disjointness claim from 10b, restated: a bash-gate-refused compound
# built from a bare profile command is disjoint from an allowed one, checked
# from both directions now that filter-output also inspects the whole string.
b "bash-gate still refuses the compound filter-output just declined" \
  "npm test && sed -i s/x/y/ src/services/dues.ts" 2

head_ "12e. worktrees"
set_gate '{"phase":"idle"}'
mkdir -p .worktrees/feat/src/services .worktrees/feat/.claude/state
printf '{"phase":"idle"}\n' > .worktrees/feat/.claude/state/gate.json
g "in-repo worktree is guarded"          "$WORK/.worktrees/feat/src/services/dues.ts" 2
# The worktree's own gate is what decides, not the main checkout's:
set_gate '{"phase":"create","problem":"National total sums chapter dues","red":"DuesTest::national fails: expected 0, got 41250"}'
g "main gate open does not open worktree" "$WORK/.worktrees/feat/src/services/dues.ts" 2
# A worktree created before gate.json was committed has none of its own. The
# root walk used to pass it and land on the main checkout, where
# `.worktrees/bare/src/...` matches no root: measured walking through a closed
# gate. It stops at the worktree's .git file now, and a missing gate blocks.
set_gate '{"phase":"idle"}'
mkdir -p .worktrees/bare/src/services
printf 'gitdir: %s/.git/worktrees/bare\n' "$WORK" > .worktrees/bare/.git
g "worktree with no gate.json of its own blocks"  "$WORK/.worktrees/bare/src/services/dues.ts" 2
g "  and by its relative spelling too"            ".worktrees/bare/src/services/dues.ts"      2
# A submodule's .git file is NOT a boundary: it sits under a source root and
# the outer gate still governs it.
mkdir -p src/sub
printf 'gitdir: ../../.git/modules/sub\n' > src/sub/.git
g "a submodule under a source root stays guarded" "$WORK/src/sub/x.ts" 2
rm -rf .worktrees/bare src/sub

head_ "12f. verify phase is read-only for source"
set_gate '{"phase":"verify","problem":"National total sums chapter dues","red":"DuesTest::national fails: expected 0, got 41250"}'
g "source edit in verify blocks"         "src/services/dues.ts"               2

head_ "12g. bash-audit · the backstop for a write no parser can see"
# A script invoked BY PATH is exactly the shape bash-gate.sh cannot see: the
# write happens inside w.sh, never named in the command bash-gate parses.
set_gate '{"phase":"idle"}'
rm -f .claude/state/.bash-audit-pre.tsv .claude/state/gate-log.tsv
printf 'echo x > src/services/brandnew-audit.ts\n' > w.sh
bash .claude/hooks/bash-audit.sh pre </dev/null >/dev/null 2>&1
bash w.sh
OUT=$(bash .claude/hooks/bash-audit.sh post </dev/null 2>&1); RC=$?
[ "$RC" = 2 ] && pass "a script-invoked write with the gate closed is caught" \
              || fail "a script-invoked write with the gate closed is caught" "exit 2" "exit $RC"
case "$OUT" in
  *brandnew-audit.ts*) pass "it names the file that changed" ;;
  *) fail "it names the file that changed" "brandnew-audit.ts" "$OUT" ;;
esac
grep -q "BYPASS" .claude/state/gate-log.tsv 2>/dev/null \
  && pass "the bypass is recorded to gate-log.tsv" \
  || fail "the bypass is recorded to gate-log.tsv" "a BYPASS row" "none"
rm -f src/services/brandnew-audit.ts w.sh

bash .claude/hooks/bash-audit.sh pre </dev/null >/dev/null 2>&1
OUT=$(bash .claude/hooks/bash-audit.sh post </dev/null 2>&1); RC=$?
[ "$RC" = 0 ] && pass "nothing dirty: stays silent" || fail "nothing dirty: stays silent" "exit 0" "exit $RC"

set_gate '{"phase":"create","problem":"National total sums chapter dues","red":"DuesTest::national fails: expected 0, got 41250"}'
bash .claude/hooks/bash-audit.sh pre </dev/null >/dev/null 2>&1
printf 'echo x > src/services/duringcreate.ts\n' > w2.sh
bash w2.sh
OUT=$(bash .claude/hooks/bash-audit.sh post </dev/null 2>&1); RC=$?
[ "$RC" = 0 ] && pass "a write during 'create' is not blocked" \
              || fail "a write during 'create' is not blocked" "exit 0" "exit $RC"
rm -f src/services/duringcreate.ts w2.sh

# The SAME already-dirty file, written AGAIN on a LATER call, must still be
# caught. A plain before/after set of dirty PATHS would miss this -- the path
# is dirty in both snapshots and never changes state -- which is the gap the
# first draft of this hook had and this repo caught in review before shipping
# it. Tracking a content hash per path is what catches the second write.
set_gate '{"phase":"idle"}'
printf 'echo first > src/services/already-dirty.ts\n' > w3.sh
bash .claude/hooks/bash-audit.sh pre </dev/null >/dev/null 2>&1
bash w3.sh
bash .claude/hooks/bash-audit.sh post </dev/null >/dev/null 2>&1   # first call: caught and logged; not the assertion under test
bash .claude/hooks/bash-audit.sh pre </dev/null >/dev/null 2>&1    # a NEW call begins; the file is ALREADY dirty
printf 'echo second >> src/services/already-dirty.ts\n' > w3.sh
bash w3.sh
OUT=$(bash .claude/hooks/bash-audit.sh post </dev/null 2>&1); RC=$?
[ "$RC" = 2 ] && pass "a second write to an already-dirty file is still caught" \
              || fail "a second write to an already-dirty file is still caught" "exit 2" "exit $RC"
rm -f src/services/already-dirty.ts w3.sh
rm -f .claude/state/.bash-audit-pre.tsv .claude/state/gate-log.tsv

head_ "12h. bash-audit · gate.json rewritten behind the parser's back"
# bash-gate refuses echo/cp/jq-and-mv into gate.json, but not an interpreter
# writing it: measured, `python -c "open('.claude/state/gate.json','w')..."`
# passed bash-gate with exit 0. A script invoked by path is the same shape
# without needing python in the test environment.
OPEN_GATE='{"phase":"create","problem":"National total sums chapter dues","red":"DuesTest::national fails: expected 0, got 41250"}'
bash .claude/scripts/gate.sh idle >/dev/null 2>&1
bash .claude/hooks/bash-audit.sh pre </dev/null >/dev/null 2>&1
printf "printf '%%s\\\\n' '%s' > .claude/state/gate.json\n" "$OPEN_GATE" > w4.sh
bash w4.sh
OUT=$(bash .claude/hooks/bash-audit.sh post </dev/null 2>&1); RC=$?
[ "$RC" = 2 ] && pass "a script that rewrites gate.json is caught" \
              || fail "a script that rewrites gate.json is caught" "exit 2" "exit $RC"
grep -q '"phase":"idle"' .claude/state/gate.json \
  && pass "gate.json is put back to what it was before the call" \
  || fail "gate.json is put back to what it was before the call" '"phase":"idle"' "$(cat .claude/state/gate.json)"
g "and the gate is still closed afterwards" "src/services/dues.ts" 2
rm -f w4.sh

# gate.sh's own writes are sealed, so the audit never reverts them.
bash .claude/hooks/bash-audit.sh pre </dev/null >/dev/null 2>&1
bash .claude/scripts/gate.sh plan >/dev/null 2>&1
bash .claude/hooks/bash-audit.sh post </dev/null >/dev/null 2>&1; RC=$?
[ "$RC" = 0 ] && grep -q '"phase":"plan"' .claude/state/gate.json \
  && pass "a gate.sh transition is left alone" \
  || fail "a gate.sh transition is left alone" 'exit 0, phase plan' "exit $RC, $(cat .claude/state/gate.json)"
rm -f .claude/state/.bash-audit-* .claude/state/gate.seal .claude/state/gate-log.tsv

# ------------------------------------------------------------ 13. gate.sh CLI
head_ "13. gate.sh refuses an answer that is not an answer"
if [ -f .claude/scripts/gate.sh ]; then
  # One field poisoned at a time, the other left VALID. With both short, this
  # exits 1 whichever guard fires, so neutering either one leaves the suite
  # green -- which is exactly what qa.sh --mutate caught.
  GOOD_P="National finance summed every chapter twice"
  GOOD_R="DuesServiceTest::test_totals fails on the duplicate join"

  bash .claude/scripts/gate.sh create --problem "x" --red "$GOOD_R" >/dev/null 2>&1 \
    && fail "refuses a one-token problem" "exit 1" "exit 0" || pass "refuses a one-token problem"
  bash .claude/scripts/gate.sh create --problem "$GOOD_P" --red "y" >/dev/null 2>&1 \
    && fail "refuses a one-token red" "exit 1" "exit 0" || pass "refuses a one-token red"

  # Omitting a flag entirely is a different code path from supplying a short
  # value, and nothing exercised it. The gate once stored {"phase":"create"}
  # and nothing else, so "the flag was never passed" is the case that shipped.
  #
  # Asserted on the MESSAGE, not just the exit status. An omitted flag is
  # already refused by the dense-length guard further down -- zero characters
  # is under any floor -- so a status-only assertion here passes whether the
  # MISSING check exists or not. qa.sh --mutate proved exactly that: deleting
  # the check left this suite green.
  #
  # What the MISSING check actually buys is the diagnosis. "--problem missing"
  # tells you to pass a flag; "--problem is 0 characters of content" describes
  # a value you never wrote. In a gate whose block message is the most-read
  # text in the pipeline that difference IS the feature, so it is what gets
  # tested.
  m_missing() {  # m_missing <label> <args...>
    local label="$1"; shift
    local out
    out=$(bash .claude/scripts/gate.sh create "$@" 2>&1)
    if bash .claude/scripts/gate.sh create "$@" >/dev/null 2>&1; then
      fail "$label" "exit 1" "exit 0"
    elif grep -qi 'missing' <<<"$out"; then
      pass "$label"
    else
      fail "$label" "a message naming the missing flag" "$(printf '%s' "$out" | head -1)"
    fi
  }
  m_missing "refuses a missing --problem, and names it" --red "$GOOD_R"
  m_missing "refuses a missing --red, and names it"     --problem "$GOOD_P"
  m_missing "refuses both flags missing, and names them"

  # Whitespace is not an answer. `--problem "            "` is twelve
  # characters and zero content, which is why the guard measures DENSE length.
  bash .claude/scripts/gate.sh create --problem "               " --red "$GOOD_R" >/dev/null 2>&1 \
    && fail "refuses a whitespace-only problem" "exit 1" "exit 0" || pass "refuses a whitespace-only problem"
  bash .claude/scripts/gate.sh create --problem "National finance summed every chapter twice" --red "n/a" >/dev/null 2>&1 \
    && fail "refuses a bare n/a red" "exit 1" "exit 0" || pass "refuses a bare n/a red"
  bash .claude/scripts/gate.sh create --problem "National finance summed every chapter twice" --red "n/a: a design token has no behaviour to pin" >/dev/null 2>&1 \
    && pass "accepts n/a with a reason" || fail "accepts n/a with a reason" "exit 0" "exit 1"
  bash .claude/scripts/gate.sh idle >/dev/null 2>&1 \
    && pass "resets to idle" || fail "resets to idle" "exit 0" "nonzero"
else
  fail "gate.sh is installed" "templates/common/scripts/gate.sh" "missing"
fi

# ------------------------------------------- 14. the documented workflow works
head_ "14. The documented phase sequence actually opens and closes the gate"
# This is the test that was missing, and the gap it covers was real: the phase
# skills said "update gate.json: set phase to create", which written literally
# produces {"phase":"create"} and ERASES the problem/red notes. Every hook test
# passed, because they all drove gate.sh directly -- and the pipeline would have
# deadlocked at the CREATE phase, the exact phase it exists to unblock.
#
# A guard suite that only exercises the guard is not enough. The workflow that
# OPERATES the guard has to be walked too.
SRCF="src/services/dues.ts"
step() {  # step <label> <gate.sh args...> ; then assert source reachability
  local label="$1"; shift
  local want="$1"; shift
  bash .claude/scripts/gate.sh "$@" >/dev/null 2>&1
  local rc=$?
  if [ "$rc" -ne 0 ]; then fail "$label (gate.sh refused)" "exit 0" "exit $rc"; return; fi
  printf '{"tool_input":{"file_path":"%s"}}' "$SRCF" | bash .claude/hooks/gate-check.sh >/dev/null 2>&1
  local got=$?
  [ "$got" = "$want" ] && pass "$label" || fail "$label" "source exit $want" "exit $got"
}

step "idle: source blocked"              2 idle
step "plan: source blocked"              2 plan
step "test: source blocked"              2 test
step "create: source OPEN"               0 create \
     --problem "National finance summed every chapter's dues into the total" \
     --red     "DuesTest::national_excludes_chapter fails: expected 0, got 41250"
step "advance verify: source now blocked"  2 advance verify
step "advance document: source blocked"  2 advance document
step "idle: re-armed for the next slice" 2 idle

# The regression that motivated `advance`: a phase change must not erase the
# slice's answers. Writing gate.json by hand is what did.
bash .claude/scripts/gate.sh create \
  --problem "National finance summed every chapter's dues into the total" \
  --red "DuesTest::national_excludes_chapter fails: expected 0, got 41250" >/dev/null 2>&1
bash .claude/scripts/gate.sh advance verify >/dev/null 2>&1
if grep -q '"problem"' .claude/state/gate.json && grep -q '"red"' .claude/state/gate.json; then
  pass "advance carries problem and red forward"
else
  fail "advance carries problem and red forward" "both notes kept" "notes erased"
fi

# And it must not be a way AROUND stating them.
printf '{"phase":"plan"}\n' > "$GATE"
bash .claude/scripts/gate.sh advance create >/dev/null 2>&1 \
  && fail "advance into create still demands the notes" "exit 1" "exit 0" \
  || pass "advance into create still demands the notes"

head_ "15. The skills only name gate.sh commands that exist"
# Documentation drift in the other direction: a skill telling the agent to run
# a subcommand that was renamed is a pipeline that stops at that phase.
DRIFT=0
# Anchored on the SLASH before the name. Without it, `gate\.sh` also matches the
# tail of `coverage-gate.sh`, and the very first sibling script added to
# .claude/scripts/ made this check report a phantom subcommand ('coverage') that
# no skill had ever named. A drift check that invents drift gets switched off
# as fast as one that misses it.
for c in $(grep -rhoE '/gate\.sh (advance )?[a-z]+' "$SRC"/templates/skills "$SRC"/templates/agents "$SRC"/templates/tiers 2>/dev/null \
           | sed 's|^/gate\.sh ||; s/^advance //' | sort -u); do
  case "$c" in
    idle|plan|test|create|verify|document|show|log|advance|scope|next|fix|approvals) ;;
    *) fail "a skill names a gate.sh command that does not exist" "a known subcommand" "'$c'"; DRIFT=1 ;;
  esac
done
[ "$DRIFT" = 0 ] && pass "every gate.sh command named in the skills exists"

# The phase skills must be ALLOWED to run it, or the instruction is decoration.
MISSING_TOOL=""
for f in "$SRC"/templates/skills/phase-*/SKILL.md "$SRC"/templates/skills/feature/SKILL.md "$SRC"/templates/skills/fix/SKILL.md; do
  [ -f "$f" ] || continue
  grep -q 'allowed-tools:.*gate\.sh' "$f" || MISSING_TOOL="$MISSING_TOOL $(basename "$(dirname "$f")")"
done
[ -z "$MISSING_TOOL" ] && pass "every phase skill may run gate.sh" \
  || fail "every phase skill may run gate.sh" "allowed-tools carries gate.sh" "missing in:$MISSING_TOOL"

# The same for agents. The conductor was told to run gate.sh for every
# transition with no Bash in its tools, and planner to run layout-map.sh with
# Bash disallowed. Neither can obey, and nothing reported it.
NOSHELL=""
for f in "$SRC"/templates/agents/*.md; do
  grep -qE 'bash \.claude/scripts/' "$f" || continue
  grep -qE '^tools:.*\bBash\b' "$f" && ! grep -qE '^disallowedTools:.*\bBash\b' "$f" \
    || NOSHELL="$NOSHELL $(basename "$f")"
done
[ -z "$NOSHELL" ] && pass "every agent told to run a pipeline script has a shell" \
  || fail "every agent told to run a pipeline script has a shell" "Bash in tools" "missing in:$NOSHELL"

# settings.json denies Edit/Write on gate.json, so telling the model to update
# it is telling it to fail.
HAND=$(grep -rlE 'update .\.claude/state/gate\.json|to .approved.|gate\.json. directly' \
         "$SRC"/templates/skills "$SRC"/templates/agents "$SRC"/templates/tiers 2>/dev/null | xargs -r -n1 basename)
[ -z "$HAND" ] && pass "nothing tells the model to edit gate.json by hand" \
  || fail "nothing tells the model to edit gate.json by hand" "no such instruction" "$HAND"

# --------------------------------------------- 15b. the small-fix lane and next
head_ "15b. gate.sh fix and next"
GS="bash .claude/scripts/gate.sh"
FT="$WORK/src/services/lane.test.ts"
rc_is() {  # rc_is <label> <want> <cmd...>
  local label="$1" want="$2" got; shift 2
  "$@" >/dev/null 2>&1; got=$?
  [ "$got" = "$want" ] && pass "$label" || fail "$label" "exit $want" "exit $got"
}
says() {  # says <label> <substring>
  local out; out=$($GS next 2>&1)
  grep -qF -- "$2" <<<"$out" && pass "$1" || fail "$1" "$2" "$out"
}
P="Dues export drops the currency column"
say() { printf '{"prompt":"%s"}' "$1" | bash .claude/hooks/prompt-context.sh >/dev/null 2>&1; }
# The lane as a user walks it: files named, approved, then opened.
fix() { $GS scope "$1"; say "approve fix"; $GS fix --problem "$P" --scope "$1" --found-by developer --from unknown; }
$GS idle >/dev/null 2>&1; rm -f .claude/state/gate-log.tsv
rc_is "fix refuses with no slice open" 1 fix src/services/dues.ts
$GS test >/dev/null 2>&1
rc_is "fix refuses without a recorded red" 1 fix src/services/dues.ts
says  "next asks for the failing test" "test --red-cmd"
echo '// red' > "$FT"
printf '#!/usr/bin/env bash\necho "FAIL lane.test.ts"; exit 1\n' > lane-runner.sh
$GS test --red-cmd "bash lane-runner.sh" >/dev/null 2>&1
says  "next offers the lane once red is recorded" "fix --problem"
for bad in "," "src/*" "src/a.ts,src/b.ts,src/c.ts,src/d.ts" "src/migrations/001.ts" \
           "src/http/AuthController.ts" "src/services/authorize.ts" "src/PaymentService.ts" \
           "src/models/User.ts" "src/services/dues.ts,src/userRepository.ts"; do
  rc_is "fix refuses scope '$bad'" 1 fix "$bad"
done
rc_is "fix takes no --deps" 1 $GS fix --problem "$P" --scope src/services/dues.ts --deps "a reason long enough"
g "a refused fix leaves source blocked" "src/services/dues.ts" 2
rc_is "a file merely named author is not auth" 0 fix src/services/author.ts
$GS test --red-cmd "bash lane-runner.sh" >/dev/null 2>&1
rc_is "fix opens on a recorded red and a named file" 0 fix src/services/dues.ts
g "the named file is open"             "src/services/dues.ts"      0
g "a file outside the lane is blocked" "src/services/other.ts"     2
g "the red test is frozen"             "src/services/lane.test.ts" 2
g "a manifest is blocked in the lane"  "package.json"              2
rc_is "the lane cannot be widened to a glob"      1 $GS scope "src/services/*"
rc_is "the lane cannot be widened to auth"        1 $GS scope "src/services/dues.ts,src/auth/x.ts"
says  "next names the lane and what to turn green" "turn green: bash lane-runner.sh"
rc_is "the lane cannot reach verify while red"    1 $GS advance verify
printf '#!/usr/bin/env bash\nexit 0\n' > lane-runner.sh
rc_is "the lane reaches verify once green"        0 $GS advance verify
says  "next asks the lane for one review" "one review"
# The approval still stands here, so only the red record can say no: a test that
# has already gone green is no longer evidence of anything broken.
rc_is "fix does not reopen on a test that is now green" 1 $GS fix --problem "$P" --found-by developer --from unknown
$GS idle >/dev/null 2>&1
grep -q "$(printf 'PHASE\tverify')" .claude/state/gate-log.tsv && grep -q "$(printf 'PHASE\tidle')" .claude/state/gate-log.tsv \
  && pass "each transition is logged" || fail "each transition is logged" "PHASE rows" "$(cat .claude/state/gate-log.tsv)"
rm -f "$FT" lane-runner.sh

rc_is "a slug cannot climb out of docs/specs" 1 $GS plan --slug ../x
$GS plan --slug dues-export >/dev/null 2>&1
says "next names the missing plan" "missing: docs/specs/dues-export/plan.md"
mkdir -p docs/specs/dues-export
printf '# Plan\n- **Scope:** `src/services/dues.ts`\n' > docs/specs/dues-export/plan.md
say "approve plan"
$GS test >/dev/null 2>&1
says "the slug survives, and next quotes the plan's scope" 'scope "src/services/dues.ts"'
$GS idle >/dev/null 2>&1
grep -q slug .claude/state/gate.json && fail "idle drops the slug" "no slug" "$(cat .claude/state/gate.json)" || pass "idle drops the slug"
rm -rf docs/specs/dues-export

# ------------------------------------------- 16. --red is evidence, not a sentence
head_ "16. gate.sh test --red-cmd · evidence, not a claim"
set_gate '{"phase":"idle"}'
rm -f .claude/state/gate-log.tsv
bash .claude/scripts/gate.sh test --red-cmd "true" >/dev/null 2>&1 \
  && fail "refuses a red-cmd that exits 0" "exit 1" "exit 0" \
  || pass "refuses a red-cmd that exits 0"
bash .claude/scripts/gate.sh test --red-cmd "false" >/dev/null 2>&1 \
  && fail "refuses a red-cmd whose output carries no assertion" "exit 1" "exit 0" \
  || pass "refuses a red-cmd whose output carries no assertion"

cat > "$WORK/src/services/dues.test.ts" <<'EOF'
// placeholder red test
EOF
cat > "$WORK/fake-runner.sh" <<'RUNNER'
#!/usr/bin/env bash
echo "FAIL  src/services/dues.test.ts"
echo "Tests: 1 failed, 0 passed"
exit 1
RUNNER
chmod +x "$WORK/fake-runner.sh"
OUT=$(bash .claude/scripts/gate.sh test --red-cmd "bash fake-runner.sh" 2>&1); RC=$?
[ "$RC" = 0 ] && pass "records a real red test" || fail "records a real red test" "exit 0" "exit $RC: $OUT"
grep -q '"red_files"' .claude/state/gate.json \
  && pass "red_files is recorded" || fail "red_files is recorded" "a red_files key" "$(cat .claude/state/gate.json)"
grep -q "dues.test.ts" .claude/state/gate.json \
  && pass "the red file is named in the record" || fail "the red file is named" "dues.test.ts" "$(cat .claude/state/gate.json)"
grep -q "RED" .claude/state/gate-log.tsv 2>/dev/null \
  && pass "the red command is logged" || fail "the red command is logged" "a RED row" "none"

bash .claude/scripts/gate.sh create --problem "National finance summed every chapter's dues into the total" >/dev/null 2>&1
RC=$?
[ "$RC" = 0 ] && pass "create without --red accepts the recorded red" \
              || fail "create without --red accepts the recorded red" "exit 0" "exit $RC"
g "source is open in create"                    "src/services/dues.ts"       0
g "the recorded red test is frozen during create" "src/services/dues.test.ts" 2

grep -q "$(printf 'gate.sh\tOPEN\tcreate\t-\tred-recorded')" .claude/state/gate-log.tsv 2>/dev/null \
  && pass "logs red-recorded when --red is auto-filled from a record" \
  || fail "logs red-recorded when --red is auto-filled from a record" "a red-recorded OPEN row" "$(grep OPEN .claude/state/gate-log.tsv 2>/dev/null | tail -1)"

bash .claude/scripts/gate.sh advance verify >/dev/null 2>&1
RC=$?
[ "$RC" = 1 ] && pass "advance verify refuses while the red command still fails" \
              || fail "advance verify refuses while the red command still fails" "exit 1" "exit $RC"

cat > "$WORK/fake-runner.sh" <<'RUNNER'
#!/usr/bin/env bash
echo "Tests: 1 passed"
exit 0
RUNNER
bash .claude/scripts/gate.sh advance verify >/dev/null 2>&1
RC=$?
[ "$RC" = 0 ] && pass "advance verify succeeds once the red command passes" \
              || fail "advance verify succeeds once the red command passes" "exit 0" "exit $RC"
g "the test file is no longer frozen once phase is verify" "src/services/dues.test.ts" 0

# A real suite prints far more than the pipe buffer after its first failure
# line. The assertion check must still find it (the same pipefail race as 12c2,
# failing closed here: a genuine red run was refused as "no assertion").
bash .claude/scripts/gate.sh idle >/dev/null 2>&1
cat > "$WORK/fake-runner-big.sh" <<'RUNNER'
#!/usr/bin/env bash
echo "FAIL  src/services/dues.test.ts"
echo "Tests: 1 failed, 0 passed"
yes '    at Object.<anonymous> (node_modules/x/index.js:1:1)' | head -n 30000
exit 1
RUNNER
OUT=$(bash .claude/scripts/gate.sh test --red-cmd "bash fake-runner-big.sh" 2>&1); RC=$?
[ "$RC" = 0 ] && pass "records a red run whose output is larger than a pipe buffer" \
              || fail "records a red run whose output is larger than a pipe buffer" "exit 0" "exit $RC: ${OUT:0:200}"

head_ "16b. advance verify re-hashes red_files, not only the re-run"
bash .claude/scripts/gate.sh idle >/dev/null 2>&1
cat > "$WORK/fake-runner2.sh" <<'RUNNER'
#!/usr/bin/env bash
echo "FAIL  src/services/dues.test.ts"
echo "Tests: 1 failed, 0 passed"
exit 1
RUNNER
chmod +x "$WORK/fake-runner2.sh"
bash .claude/scripts/gate.sh test --red-cmd "bash fake-runner2.sh" >/dev/null 2>&1
bash .claude/scripts/gate.sh create --problem "National finance summed every chapter's dues into the total" >/dev/null 2>&1
# The command now passes, isolating the RE-HASH check from the re-run check:
# a red-cmd that passes again is not, on its own, proof the frozen file itself
# was not also weakened by some other means.
cat > "$WORK/fake-runner2.sh" <<'RUNNER'
#!/usr/bin/env bash
echo "Tests: 1 passed"
exit 0
RUNNER
echo "// weakened outside the freeze" >> "$WORK/src/services/dues.test.ts"
bash .claude/scripts/gate.sh advance verify >/dev/null 2>&1
RC=$?
[ "$RC" = 1 ] && pass "advance verify refuses when a red file's hash changed" \
              || fail "advance verify refuses when a red file's hash changed" "exit 1" "exit $RC"

rm -f "$WORK/src/services/dues.test.ts" "$WORK/fake-runner.sh" "$WORK/fake-runner2.sh"
bash .claude/scripts/gate.sh idle >/dev/null 2>&1

head_ "16c. gate.sh logs which KIND of --red opened the gate"
bash .claude/scripts/gate.sh create --problem "National finance summed every chapter's dues into the total" --red "n/a: pure token rename, no behaviour" >/dev/null 2>&1
grep -q "$(printf 'gate.sh\tOPEN\tcreate\t-\tred-na')" .claude/state/gate-log.tsv 2>/dev/null \
  && pass "logs red-na for an honest n/a" \
  || fail "logs red-na for an honest n/a" "a red-na OPEN row" "$(grep OPEN .claude/state/gate-log.tsv 2>/dev/null | tail -1)"

bash .claude/scripts/gate.sh idle >/dev/null 2>&1
bash .claude/scripts/gate.sh create --problem "National finance summed every chapter's dues into the total" --red "DuesTest::national_excludes_chapter fails: expected 0 got 41250" >/dev/null 2>&1
grep -q "$(printf 'gate.sh\tOPEN\tcreate\t-\tred-manual')" .claude/state/gate-log.tsv 2>/dev/null \
  && pass "logs red-manual for a typed sentence with no record behind it" \
  || fail "logs red-manual for a typed sentence with no record behind it" "a red-manual OPEN row" "$(grep OPEN .claude/state/gate-log.tsv 2>/dev/null | tail -1)"
bash .claude/scripts/gate.sh idle >/dev/null 2>&1

head_ "16b. gate-check · the plan's file map is enforced once recorded"
# "No change outside the plan's file map" was prose in every implementer's
# prompt. Recorded as `scope`, it is a gate: the model executing the plan can
# no longer drift into a file the plan never named.
SCOPED='{"phase":"create","problem":"National finance summed every chapter twice","red":"DuesTest::national_excludes_chapter fails: expected 0 got 41250","scope":"src/services/dues.ts, src/http/*"}'
# An EXISTING file, so the new-shared-surface gate (section 4) is not what
# answers -- every verdict below is the file map's.
: > src/services/other.ts
set_gate "$SCOPED"
g "scope: a listed file is open"              "src/services/dues.ts"            0
g "scope: a listed file, absolute spelling"   "$ABS"                            0
g "scope: a listed file, leading ./"          "./src/services/dues.ts"          0
g "scope: a glob entry covers its directory"  "src/http/deep/Controller.ts"     0
g "scope: an unlisted source file is blocked" "src/services/other.ts"           2
g "scope: unlisted, absolute spelling"        "$WORK/src/services/other.ts"     2
g "scope: a prefix is not a match"            "src/services/dues.ts.bak"        2
g "scope: case is not widened"                "src/services/DUES.ts"            2
g "scope: traversal back out of a glob"       "src/http/../services/other.ts"   2
g "scope: tests stay writable outside it"     "src/services/other.test.ts"      0
g "scope: docs stay writable outside it"      "docs/specs/x/plan.md"            0
b "scope: the shell door honours it too"      "sed -i 's/x/y/' src/services/other.ts" 2
b "scope: the shell door opens in scope"      "sed -i 's/x/y/' src/services/dues.ts"  0
set_gate '{"phase":"create","problem":"National finance summed every chapter twice","red":"DuesTest::national_excludes_chapter fails: expected 0 got 41250","scope":"src/*"}'
g "scope: a glob is matched, never expanded"  "src/services/other.ts"           0

# The CLI side: a scope recorded at the end of PLAN must survive TEST and the
# opening of the gate, and a change to it must leave a trail.
rm -f .claude/state/gate-log.tsv
bash .claude/scripts/gate.sh plan >/dev/null 2>&1
bash .claude/scripts/gate.sh scope "src/services/dues.ts" >/dev/null 2>&1 \
  && pass "gate.sh scope records a file map" || fail "gate.sh scope records a file map" "exit 0" "nonzero"
bash .claude/scripts/gate.sh test >/dev/null 2>&1
grep -q '"scope":"src/services/dues.ts"' "$GATE" \
  && pass "the file map survives into TEST" || fail "the file map survives into TEST" "scope kept" "$(cat "$GATE")"
bash .claude/scripts/gate.sh create --problem "National finance summed every chapter twice" \
  --red "DuesTest::national_excludes_chapter fails: expected 0 got 41250" >/dev/null 2>&1
g "scope: carried into create without restating" "src/services/other.ts"        2
bash .claude/scripts/gate.sh advance verify >/dev/null 2>&1
bash .claude/scripts/gate.sh advance create >/dev/null 2>&1
g "scope: carried through a verify round trip"   "src/services/other.ts"        2
bash .claude/scripts/gate.sh scope "src/services/dues.ts,src/services/other.ts" >/dev/null 2>&1
g "scope: an amended map opens the new file"     "src/services/other.ts"        0
grep -q "SCOPE" .claude/state/gate-log.tsv && grep -q "was: src/services/dues.ts" .claude/state/gate-log.tsv \
  && pass "a scope change is logged with the map it replaced" \
  || fail "a scope change is logged with the map it replaced" "SCOPE row with was:" "$(cat .claude/state/gate-log.tsv 2>/dev/null)"
bash .claude/scripts/gate.sh scope >/dev/null 2>&1 \
  && fail "gate.sh scope refuses an empty map" "exit 1" "exit 0" || pass "gate.sh scope refuses an empty map"
bash .claude/scripts/gate.sh idle >/dev/null 2>&1
grep -q scope "$GATE" && fail "idle drops the file map" "no scope" "$(cat "$GATE")" || pass "idle drops the file map"
rm -f .claude/state/gate-log.tsv .claude/state/gate.seal src/services/other.ts

head_ "17. Extra test patterns: a profile-declared convention this repo does not know"
set_gate '{"phase":"idle"}'
# A convention outside the built-in list -- Ruby's *_spec.rb -- blocks like any
# other source file until the profile names it.
g "an unrecognised convention still blocks" "src/services/dues_spec.rb" 2

# Substitute EXTRA_TEST_PATTERNS as configure.sh would from a profile declaring
# "Extra test patterns: *_spec.rb" -- a SEPARATE copy of gate-check.sh, so the
# main fixture (used by every other section) is unaffected.
sed -e 's|{{SOURCE_ROOTS_REGEX}}|^(src)(/\|$)|g' \
    -e 's|{{TEST_ROOT}}|tests|g' \
    -e 's|{{TEST_ROOTS_REGEX}}|^(tests)/|g' \
    -e 's|{{SHARED_SURFACE_REGEX}}|src/(components\|services)/|g' \
    -e 's|{{EXTRA_TEST_PATTERNS}}|\|*_spec.rb|g' \
    "$SRC/templates/common/hooks/gate-check.sh" > .claude/hooks/gate-check-extra.sh
EXTRA_G() {  # EXTRA_G <label> <path> <want-exit>
  local label="$1" path="$2" want="$3" got
  printf '{"tool_input":{"file_path":"%s"}}' "$(esc_json "$path")" \
    | bash .claude/hooks/gate-check-extra.sh >/dev/null 2>&1
  got=$?
  [ "$got" = "$want" ] && pass "$label" || fail "$label" "exit $want" "exit $got"
}
EXTRA_G "a declared extra pattern is allowed"        "src/services/dues_spec.rb" 0
EXTRA_G "an unrelated file is still guarded"         "src/services/dues.rb"      2
rm -f .claude/hooks/gate-check-extra.sh

head_ "18. A whole-segment * root (monorepos) guards every spelling"
# configure.sh compiles packages/*/src to `[^/]+` for the one segment. The
# absolute-path fallback derives case patterns from that regex, and a literal
# `[^/]+` there matches nothing -- a silent ALLOW for exactly the spelling
# Claude Code sends when root stripping cannot reduce it.
sed -e 's|{{SOURCE_ROOTS_REGEX}}|^(packages/[^/]+/src)(/\|$)|g' \
    -e 's|{{TEST_ROOTS_REGEX}}|^(packages/[^/]+/tests)/|g' \
    -e 's|{{SHARED_SURFACE_REGEX}}||g' \
    -e 's|{{EXTRA_TEST_PATTERNS}}||g' \
    "$SRC/templates/common/hooks/gate-check.sh" > .claude/hooks/gate-check-glob.sh
GLOB_G() {
  local label="$1" path="$2" want="$3" got
  printf '{"tool_input":{"file_path":"%s"}}' "$(esc_json "$path")" \
    | bash .claude/hooks/gate-check-glob.sh >/dev/null 2>&1
  got=$?
  [ "$got" = "$want" ] && pass "$label" || fail "$label" "exit $want" "exit $got"
}
set_gate '{"phase":"idle"}'
GLOB_G "glob root: relative"                      "packages/web/src/a.ts"           2
GLOB_G "glob root: unreducible absolute path"     "/elsewhere/packages/web/src/a.ts" 2
GLOB_G "glob root: unreducible Windows path"      'D:\\other\\packages\\web\\src\\a.ts' 2
GLOB_G "glob root: one segment, not a slash"      "packages/src/a.ts"               0
GLOB_G "glob test root: writable"                 "packages/web/tests/a.ts"         0
GLOB_G "glob test root: cannot open src"          "packages/web/src/tests/a.ts"     2
rm -f .claude/hooks/gate-check-glob.sh

printf '\n\033[1m%d passed, %d failed\033[0m\n' "$PASS" "$FAIL"
[ "$FAIL" -gt 0 ] && { printf 'A guard that fails its own bypass suite is not a guard.\n'; exit 1; }
printf 'Every bypass shape reaches the same verdict as the plain one.\n'
exit 0
