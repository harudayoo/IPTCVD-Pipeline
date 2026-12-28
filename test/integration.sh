#!/usr/bin/env bash
#
# IPTCVD Pipeline integration test
#
# qa.sh checks the templates. verify.sh checks one install. This exercises the
# full lifecycle — install, configure, verify, upgrade, switch tier, uninstall
# — across six stacks and the edge cases that have actually broken before.
#
# Sections G2 and G3 are regressions for two shipped bugs, both of which made
# the pipeline silently stop enforcing its central promise. Do not delete them.
#
# Requires: bash, git, jq, python3. Writes only under a temp directory.
#
set -uo pipefail
S="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d "${TMPDIR:-/tmp}/iptcvd-pipeline-it.XXXXXX")"
trap 'rm -rf "$W"' EXIT
P=0; F=0; S_=0
ok()  { printf '  \033[32mok  \033[0m %s\n' "$1"; P=$((P+1)); }
no()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; F=$((F+1)); }
# A case this PLATFORM cannot stage is not a case that failed, and reporting it
# as red trains people to ignore a red. It is not a pass either, so it gets its
# own colour, its own counter and a reason -- never a silent skip.
skip(){ printf '  \033[33mSKIP\033[0m %s\n' "$1"; S_=$((S_+1)); }
hd()  { printf '\n\033[1m%s\033[0m\n' "$1"; }
strip(){ sed 's/\x1b\[[0-9;]*m//g'; }

mk() { # mk <dir> <stack>
  rm -rf "$1"; mkdir -p "$1"; ( cd "$1" || exit
  git init -q . && git config user.email t@t && git config user.name t
  case "$2" in
    node)   mkdir -p src/styles tests; touch tsconfig.json src/styles/tokens.css
            echo 'export const a=1' > src/a.ts
            echo '{"name":"n","scripts":{"dev":"vite","test":"vitest run","build":"vite build","lint":"eslint --fix .","typecheck":"tsc --noEmit"}}' > package.json ;;
    laravel) mkdir -p app tests vendor/bin resources/css; touch resources/css/tokens.css
            echo '{"require":{"laravel/framework":"^11"}}' > composer.json
            echo 'x' > app/S.php; touch vendor/bin/pint vendor/bin/phpstan ;;
    python) mkdir -p src tests; echo 'x=1' > src/a.py; echo '[project]' > pyproject.toml ;;
    go)     mkdir -p src; echo 'package main' > src/m.go; printf 'module d\n\ngo 1.22\n' > go.mod ;;
    rust)   mkdir -p src; echo 'fn main(){}' > src/main.rs; printf '[package]\nname="d"\n' > Cargo.toml ;;
    dotnet) mkdir -p WebSite SQLScripts; echo '<Project Sdk="Microsoft.NET.Sdk.Web"/>' > WebSite/WebSite.csproj
            echo 'class A {}' > WebSite/A.cs; echo 'select 1;' > SQLScripts/s.sql ;;
    empty)  : ;;
  esac
  git add -A >/dev/null 2>&1; git commit -qm i >/dev/null 2>&1 || true )
}

fill() { # fill <dir> — confirm the profile with plausible values
  python3 - "$1" <<'PY'
import re,sys,pathlib
p=pathlib.Path(sys.argv[1])/'docs/setup/PROFILE.md'
if not p.exists(): sys.exit(0)
t=p.read_text()
# The root has to EXIST: configure.sh refuses a profile whose declared roots
# are all missing. Laravel keeps its code in app/; an empty repo gets a src/.
root=pathlib.Path(sys.argv[1])
src_root='app' if (root/'app').is_dir() and not (root/'src').is_dir() else 'src'
(root/src_root).mkdir(exist_ok=True)
generic={'Dev command':'`true`','Test command (non-watching)':'`true`','Single-test command':'`true`',
 'Format command (fixes)':'`true`','Type-check command':'`true`','Build command':'`true`',
 'Dependency audit command':'`true`','Source roots':src_root,'Front-end root':src_root,'Test root':'tests',
 'Design token file':'src/styles/tokens.css','Has UI':'yes','Project name':'demo','Stack':'test',
 'Package manager':'npm'}
out=[]
for line in t.splitlines():
    m=re.match(r'^\|\s*([^|]+?)\s*\|',line)
    if m and m.group(1) in generic:
        parts=line.split('|'); parts[2]=' %s '%generic[m.group(1)]; line='|'.join(parts)
    out.append(line)
p.write_text('\n'.join(out)+'\n')
PY
}

# ---------------------------------------------------------------- stacks
hd "A. Install + configure + verify across stacks (max20x)"
for stack in node laravel python go rust empty; do
  d="$W/$stack"; mk "$d" "$stack"
  if $S/install.sh --plan max20x --target "$d" >/dev/null 2>&1; then
    fill "$d"
    $S/configure.sh --target "$d" >/dev/null 2>&1
    if $S/verify.sh --target "$d" >"$W/v_$stack.log" 2>&1; then
      ok "$stack: install → configure → verify ($(grep -oE '[0-9]+ passed' "$W/v_$stack.log" | head -1))"
    else
      no "$stack: verify failed"; grep -E 'FAIL' "$W/v_$stack.log" | strip | head -3 | sed 's/^/       /'
    fi
  else
    no "$stack: install failed"
  fi
done

# ------------------------------------------------------ roots that fit the repo
hd "A2. Source roots describe THIS repository"
# Seen in the field: a .NET repo (WebSite/, SQLScripts/, Reports/) configured
# with "src,app,lib". It installed, verified, and guarded nothing.
d="$W/dotnet"; mk "$d" dotnet
$S/install.sh --plan pro --target "$d" >/dev/null 2>&1
grep -qE '^\| Source roots \| WebSite \|' "$d/docs/setup/PROFILE.md" \
  && ok ".NET: the csproj directory is detected as the source root" \
  || no ".NET: source root not detected ($(grep 'Source roots' "$d/docs/setup/PROFILE.md"))"
sed -i 's/NEEDS_REVIEW/true/g' "$d/docs/setup/PROFILE.md"
out=$($S/configure.sh --target "$d" 2>&1 | strip)
case "$out" in
  *"NOT guarded"*SQLScripts*) ok "configure names tracked code outside every root (SQLScripts)" ;;
  *) no "configure did not warn about SQLScripts/ being unguarded" ;;
esac
sed -i 's/^| Source roots | WebSite |/| Source roots | src,app,lib |/' "$d/docs/setup/PROFILE.md"
$S/configure.sh --target "$d" >/dev/null 2>&1 \
  && no "configure accepted roots that exist nowhere in the repo" \
  || ok "configure refuses roots that exist nowhere in the repo"

hd "A3. Layouts the old literal roots could not describe"
# Field report: monorepos, Maven trees and personal layouts each had code in
# places a list of literal top-level directory names could not express, so it
# was either left unguarded or guarded too broadly.
# gc <dir> <path> -> the gate-check exit code for that path, gate CLOSED.
gc() { ( cd "$1" && printf '{"tool_input":{"file_path":"%s"}}' "$2" \
         | bash .claude/hooks/gate-check.sh >/dev/null 2>&1; echo $? ); }

d="$W/mono"; rm -rf "$d"; mkdir -p "$d"
( cd "$d" && git init -q . && git config user.email t@t && git config user.name t
  mkdir -p packages/web/src packages/web/tests packages/api/src packages/api/tests packages/api/scripts
  echo 'export const a=1' > packages/web/src/a.ts; echo 'export const b=1' > packages/api/src/b.ts
  echo 'x' > packages/api/scripts/seed.ts
  echo '{"name":"m","private":true,"workspaces":["packages/*"],"scripts":{"test":"vitest run"}}' > package.json
  git add -A && git commit -qm i )
$S/install.sh --plan pro --target "$d" >/dev/null 2>&1
grep -qE '^\| Source roots \| packages/\*/src \|' "$d/docs/setup/PROFILE.md" \
  && ok "monorepo: detected as packages/*/src" \
  || no "monorepo: roots not detected ($(grep 'Source roots' "$d/docs/setup/PROFILE.md"))"
grep -qE '^\| Test root \| packages/\*/tests \|' "$d/docs/setup/PROFILE.md" \
  && ok "monorepo: per-package test roots detected" \
  || no "monorepo: test roots not detected ($(grep 'Test root' "$d/docs/setup/PROFILE.md"))"
sed -i 's/NEEDS_REVIEW/true/g' "$d/docs/setup/PROFILE.md"
out=$($S/configure.sh --target "$d" 2>&1 | strip)
case "$out" in
  *"NOT guarded"*packages/api*) ok "configure names the partly-covered package (packages/api/scripts)" ;;
  *) no "configure did not flag packages/api/scripts as unguarded" ;;
esac
[ "$(gc "$d" packages/web/src/a.ts)" = 2 ]        && ok "monorepo: a package's source is guarded"        || no "monorepo: packages/web/src not guarded"
[ "$(gc "$d" packages/billing/src/new.ts)" = 2 ]  && ok "monorepo: a package added later is guarded"     || no "monorepo: a new package is not guarded"
[ "$(gc "$d" "$d/packages/api/src/b.ts")" = 2 ]   && ok "monorepo: absolute spelling is guarded"         || no "monorepo: absolute spelling walks through"
[ "$(gc "$d" packages/web/tests/a.ts)" = 0 ]      && ok "monorepo: a package's test root stays writable" || no "monorepo: test root blocked"
[ "$(gc "$d" packages/web/src/tests/a.ts)" = 2 ]  && ok "monorepo: 'tests' inside src is not a test root" || no "monorepo: src/tests/ walked through as a test root"
[ "$(gc "$d" packages/web/package.json)" = 0 ]    && ok "monorepo: package config outside src is not over-guarded" || no "monorepo: packages/web/package.json blocked"
( cd "$d" && bash "$S/verify.sh" --target . >/dev/null 2>&1 ) \
  && ok "monorepo: verify.sh passes on a glob root" || no "monorepo: verify.sh fails on a glob root"
grep -q 'packages/\*/src/\*\*/\*' "$d/.claude/rules/backend.md" \
  && ok "monorepo: path-scoped rules load for every package" || no "monorepo: backend.md paths miss the glob root"

# The generated layout map: what every fresh subagent would otherwise re-read
# the tree to learn. It must name the real shape, and --check must fail on a
# new package but not on an ordinary edit.
LM="$d/.claude/skills/codebase-map/layout.md"
( cd "$d" && bash .claude/scripts/layout-map.sh >/dev/null 2>&1 )
grep -q '`packages/web/src`' "$LM" 2>/dev/null && grep -q '`packages/api/src`' "$LM" \
  && ok "layout-map: names every package root a glob matches" || no "layout-map: package roots missing from layout.md"
grep -q '`packages/api`' < <(grep -A3 'NOT guarded' "$LM" 2>/dev/null) \
  && ok "layout-map: lists the unguarded code" || no "layout-map: unguarded packages/api/scripts not listed"
( cd "$d" && echo 'export const c=1' > packages/web/src/c.ts && git add packages && git commit -qm edit \
  && bash .claude/scripts/layout-map.sh --check >/dev/null 2>&1 ) \
  && ok "layout-map --check: an edit inside known dirs is still current" || no "layout-map --check: stale on an ordinary edit"
( cd "$d" && mkdir -p packages/billing/src && echo 'x' > packages/billing/src/a.ts && git add packages && git commit -qm pkg \
  && bash .claude/scripts/layout-map.sh --check >/dev/null 2>&1 ) \
  && no "layout-map --check: a new package did not make the map stale" || ok "layout-map --check: a new package makes the map stale"

d="$W/maven"; rm -rf "$d"; mkdir -p "$d"
( cd "$d" && git init -q . && git config user.email t@t && git config user.name t
  mkdir -p src/main/java/app src/test/java/app
  echo 'class A {}' > src/main/java/app/A.java; echo 'class ATest {}' > src/test/java/app/ATest.java
  echo '<project/>' > pom.xml; git add -A && git commit -qm i )
$S/install.sh --plan pro --target "$d" >/dev/null 2>&1
grep -qE '^\| Source roots \| src/main \|' "$d/docs/setup/PROFILE.md" && grep -qE '^\| Test root \| src/test \|' "$d/docs/setup/PROFILE.md" \
  && ok "maven: src/main + src/test detected" \
  || no "maven: not detected ($(grep -E 'Source roots|Test root' "$d/docs/setup/PROFILE.md" | tr '\n' ' '))"
sed -i 's/NEEDS_REVIEW/true/g' "$d/docs/setup/PROFILE.md"
$S/configure.sh --target "$d" >/dev/null 2>&1
[ "$(gc "$d" src/main/java/app/A.java)" = 2 ]       && ok "maven: main source guarded"      || no "maven: src/main not guarded"
[ "$(gc "$d" src/test/java/app/Helper.java)" = 0 ]  && ok "maven: src/test stays writable"  || no "maven: src/test blocked (a test helper not named *Test)"

d="$W/badglob"; mk "$d" node
$S/install.sh --plan pro --target "$d" >/dev/null 2>&1
sed -i 's/NEEDS_REVIEW/true/g' "$d/docs/setup/PROFILE.md"
for bad in 'src*' 'src/**' '*' 'sr?'; do
  sed -i "s#^| Source roots | [^|]* |#| Source roots | $bad |#" "$d/docs/setup/PROFILE.md"
  $S/configure.sh --target "$d" >/dev/null 2>&1 \
    && no "configure accepted the unreadable root pattern '$bad'" \
    || ok "configure refuses the root pattern '$bad'"
done

# ------------------------------------------------------------- idempotency
hd "B. Idempotency"
d="$W/node"
# f(f(x)) == f(x). The very first install COPIES settings.json from the
# template; every later one merges it through jq, which reformats once. So
# normalise with one --force, then compare the next two runs.
$S/install.sh --plan max20x --target "$d" --force >/dev/null 2>&1
$S/configure.sh --target "$d" >/dev/null 2>&1
find "$d/.claude" -type f -exec md5sum {} \; 2>/dev/null | sort -k2 > "$W/before.md5"
$S/install.sh --plan max20x --target "$d" --force >/dev/null 2>&1
$S/configure.sh --target "$d" >/dev/null 2>&1
find "$d/.claude" -type f -exec md5sum {} \; 2>/dev/null | sort -k2 > "$W/after.md5"
# studio.json carries a timestamp; exclude it
# studio.json carries a timestamp and .backup-* is expected on a re-install
grep -vE "studio\.json|\.backup-" "$W/before.md5" > "$W/b2"
grep -vE "studio\.json|\.backup-" "$W/after.md5" > "$W/a2"
diff -q "$W/b2" "$W/a2" >/dev/null && ok "re-install + re-configure is byte-identical" \
  || { no "re-install drifts"; diff "$W/b2" "$W/a2" | head -5 | sed 's/^/       /'; }

# ---------------------------------------------------------------- dry run
hd "C. Dry run writes nothing"
d="$W/dry"; mk "$d" node
before=$(find "$d" -type f | wc -l)
$S/install.sh --plan max --target "$d" --dry-run >/dev/null 2>&1
after=$(find "$d" -type f | wc -l)
[ "$before" = "$after" ] && ok "dry-run on a clean project changed no files ($before)" || no "dry-run wrote files ($before -> $after)"

# --------------------------------------------------------- paths w/ spaces
hd "D. Path with spaces and punctuation"
d="$W/we ird (dir)"; mk "$d" node
if $S/install.sh --plan max20x --target "$d" >/dev/null 2>&1; then
  fill "$d"; $S/configure.sh --target "$d" >/dev/null 2>&1
  n=$(ls "$d/.claude/agents" 2>/dev/null | wc -l)
  [ "$n" = 24 ] && ok "installed 24 agents into a path with spaces" || no "path with spaces: got $n agents"
  $S/verify.sh --target "$d" >/dev/null 2>&1 && ok "verify passes in a path with spaces" || no "verify fails in a path with spaces"
else
  no "install failed on a path with spaces"
fi

# ------------------------------------------------------------- degradation
hd "E. Missing dependencies degrade, not crash"
d="$W/nojq"; mk "$d" node

# A PATH that has every tool the installer needs EXCEPT jq.
#
# The obvious construction -- a temp dir of links to each needed tool -- does
# not survive Git Bash. Every msys binary resolves msys-2.0.dll relative to its
# OWN location, so a relocated `dirname` or `date` dies with "error while
# loading shared libraries" and the installer collapses for a reason that has
# nothing to do with jq. That reported `no jq: install crashed` on every
# Windows run: a harness failure wearing a product failure's clothes, in the
# one suite layer whose entire job is telling those two apart.
#
# So SUBTRACT instead of rebuild: drop the directories that contain a jq from
# the real PATH and leave every tool where it already lives. Nothing moves, so
# nothing loses its libraries. Falls back to the copy sandbox where jq shares a
# directory with tools the installer needs (the usual /usr/bin case).
# A sandbox that never hid jq would pass this section without testing anything,
# and one whose tools cannot start would fail it for the wrong reason.
#
# Both halves must RUN something. `command -v` only proves a file exists and
# carries an executable bit -- which every relocated msys binary still does,
# right up until it cannot find its DLL. Checking resolution rather than
# execution is what let the copy sandbox below report itself healthy and then
# collapse inside the installer.
sandbox_ok() {
  PATH="$1" "$BASH" -c 'command -v jq' >/dev/null 2>&1 && return 1
  # rm/mkdir/cp are on the list because the installer runs them, and a wrapper
  # that execs "the next one on PATH" resolves fine and still cannot start.
  PATH="$1" "$BASH" -c 'git --version && date && dirname /a/b && sed --version && awk --version \
    && mkdir "$1" && cp "$0" "$1/" && rm -r "$1"' "$BASH" "$W/sandbox-probe.$$" \
    >/dev/null 2>&1
}

sandbox_without_jq() {   # prints a PATH, or nothing if it could not build one
  local d out="" fake p t

  # 1. SUBTRACTION: drop the PATH entries that hold a jq, keep every tool where
  #    it already lives. Nothing moves, so nothing loses its libraries.
  local IFS=:
  for d in $PATH; do
    [ -n "$d" ] || continue
    [ -x "$d/jq" ] || [ -x "$d/jq.exe" ] && continue
    out="${out:+$out:}$d"
  done
  IFS=$' \t\n'
  if [ -n "$out" ] && sandbox_ok "$out"; then printf '%s' "$out"; return; fi

  # 2. COPY FALLBACK: for the usual Linux case where jq sits in /usr/bin next to
  #    half the tools the installer needs, so subtracting it removes those too.
  fake=$(mktemp -d)
  for t in env sh git sed awk grep cat cp mkdir rm chmod date basename dirname \
           find head tail tr sort uniq ls wc python3 diff mv touch rmdir; do
    p=$(command -v "$t" 2>/dev/null) || continue
    [ -f "$p" ] || continue                     # a builtin has no binary to stage
    ln -sf "$p" "$fake/$t" 2>/dev/null || cp "$p" "$fake/$t" 2>/dev/null || true
  done
  sandbox_ok "$fake" && printf '%s' "$fake"
}

FAKE="$(sandbox_without_jq)"
if [ -z "$FAKE" ]; then
  skip "no jq: this platform cannot stage a working jq-free PATH (nothing was tested)"
elif PATH="$FAKE" "$BASH" "$S/install.sh" --plan max --target "$d" >"$W/nojq.log" 2>&1; then
  grep -q 'jq not found' "$W/nojq.log" && ok "no jq: warns explicitly" || no "no jq: installed without warning"
  [ -f "$d/.claude/settings.json" ] && ok "no jq: settings.json still written" || no "no jq: no settings.json"
else
  no "no jq: install crashed"; tail -3 "$W/nojq.log" | sed 's/^/       /'
fi
d="$W/nogit"; rm -rf "$d"; mkdir -p "$d/src"; echo '{"name":"x"}' > "$d/package.json"
$S/install.sh --plan pro --target "$d" >"$W/nogit.log" 2>&1 \
  && { grep -q 'not a git repository' "$W/nogit.log" && ok "no git repo: warns and continues" || no "no git repo: no warning"; } \
  || no "no git repo: install crashed"

# ------------------------------------------------------- existing files
hd "F. Existing project files are respected"
d="$W/existing"; mk "$d" node
printf '# My own constitution\nDo not clobber me.\n' > "$d/CLAUDE.md"
mkdir -p "$d/.claude"
printf '{"env":{"MINE":"1"},"permissions":{"deny":["Read(./vault)"]}}' > "$d/.claude/settings.json"
$S/install.sh --plan max20x --target "$d" --force >/dev/null 2>&1
grep -q 'Do not clobber me' "$d/CLAUDE.md" && ok "existing CLAUDE.md preserved" || no "CLAUDE.md was clobbered"
[ -f "$d/CLAUDE.studio.md" ] && ok "tier constitution written to CLAUDE.studio.md" || no "no CLAUDE.studio.md"
[ "$(jq -r '.env.MINE' "$d/.claude/settings.json")" = "1" ] && ok "existing settings env preserved" || no "settings env lost"
jq -e '.permissions.deny | any(.=="Read(./vault)")' "$d/.claude/settings.json" >/dev/null && ok "existing deny rule preserved" || no "deny rule lost"
jq -e '.hooks.PreToolUse | length >= 2' "$d/.claude/settings.json" >/dev/null && ok "studio hooks added" || no "studio hooks missing"

# -------------------------------------------------------------- gate behaviour
hd "G. Gate hook enforces the phase contract"
d="$W/node"; cd "$d" || exit 1
G=.claude/state/gate.json; SAVED=$(cat $G)
rc() { printf '%s' "$2" | bash .claude/hooks/gate-check.sh >/dev/null 2>&1; echo $?; }
printf '{"phase":"plan"}' > $G
[ "$(rc x '{"tool_input":{"file_path":"src/pay.ts"}}')" = 2 ] && ok "blocks src/ during plan" || no "did NOT block src/ during plan"
[ "$(rc x '{"tool_input":{"file_path":"docs/specs/a/idea.md"}}')" = 0 ] && ok "allows docs/ during plan" || no "blocked docs/"
[ "$(rc x '{"tool_input":{"file_path":"tests/a.test.ts"}}')" = 0 ] && ok "allows tests/ during plan" || no "blocked tests/"
[ "$(rc x '{"tool_input":{"file_path":"sandbox/proto.tsx"}}')" = 0 ] && ok "allows sandbox/ outside source roots (DESIGN-STACK 4)" || no "blocked sandbox/"
rcb() { printf '%s' "$2" | bash .claude/hooks/bash-gate.sh >/dev/null 2>&1; echo $?; }
[ "$(rcb x '{"tool_input":{"command":"sed -i s/a/b/ src/pay.ts"}}')" = 2 ] \
  && ok "blocks a shell write to src/ during plan" || no "shell write to src/ walked through"
[ "$(rcb x '{"tool_input":{"command":"cat src/pay.ts"}}')" = 0 ] \
  && ok "allows an ordinary read during plan" || no "blocked an ordinary read"
# The gate wants the IDEA and TEST answers, not just a phase name: a boolean
# gate certifies that a plan exists and never what it said.
printf '{"phase":"create","problem":"integration fixture: pay.ts stands in for real source","red":"n/a: synthetic fixture with no behaviour to pin"}' > $G
[ "$(rc x '{"tool_input":{"file_path":"src/pay.ts"}}')" = 0 ] && ok "allows src/ during create" || no "blocked src/ during create"
printf '%s' "$SAVED" > $G
cd "$S" >/dev/null || exit 1

hd "G2. An UNCONFIGURED gate fails closed (regression)"
# Regression: the source-root regex test used to run before the placeholder
# guard. An unsubstituted {{SOURCE_ROOTS_REGEX}} matches nothing, so every
# source write was silently ALLOWED — the inverse of this hook's contract.
d="$W/unconf"; mk "$d" node
$S/install.sh --plan pro --target "$d" >/dev/null 2>&1   # deliberately NOT configured
cd "$d" || exit 1
[ "$(rc x '{"tool_input":{"file_path":"src/pay.ts"}}')" = 2 ] \
  && ok "unconfigured gate BLOCKS source" || no "unconfigured gate allowed a source write"
[ "$(rc x '{"tool_input":{"file_path":"docs/setup/PROFILE.md"}}')" = 0 ] \
  && ok "unconfigured gate still allows docs (repair path open)" || no "unconfigured gate blocked its own repair path"
cd "$S" >/dev/null || exit 1

hd "G3. --force preserves a confirmed profile (regression)"
# Regression: --force re-rendered PROFILE.md back to NEEDS_REVIEW, so the
# documented upgrade path silently un-configured every hook.
d="$W/upgrade"; mk "$d" node
$S/install.sh --plan max --target "$d" >/dev/null 2>&1
fill "$d"; $S/configure.sh --target "$d" >/dev/null 2>&1
$S/install.sh --plan max --target "$d" --force >/dev/null 2>&1
grep -q NEEDS_REVIEW "$d/docs/setup/PROFILE.md" \
  && no "--force reset the confirmed profile to NEEDS_REVIEW" \
  || ok "--force preserved the confirmed profile"
$S/configure.sh --target "$d" >/dev/null 2>&1 \
  && ok "configure.sh still runs after --force" || no "configure.sh refuses after --force"
grep -q '{{' "$d/.claude/hooks/gate-check.sh" \
  && no "gate hook left with placeholders after the documented upgrade path" \
  || ok "gate hook stays configured through the upgrade path"

# ---------------------------------------------------------- tier lifecycle
hd "H. Tier switch both directions, then uninstall"
d="$W/tier"; mk "$d" node
$S/install.sh --plan pro --target "$d" >/dev/null 2>&1
a1=$(ls "$d/.claude/agents" | wc -l)
$S/install.sh --plan max20x --target "$d" --force >/dev/null 2>&1
a2=$(ls "$d/.claude/agents" | wc -l)
$S/install.sh --plan pro --target "$d" --force >/dev/null 2>&1
a3=$(ls "$d/.claude/agents" | wc -l)
[ "$a1" = 7 ] && [ "$a2" = 24 ] && [ "$a3" = 7 ] && ok "pro(7) → max20x(24) → pro(7), no leftovers" || no "tier switch drift: $a1 → $a2 → $a3"
$S/verify.sh --target "$d" >/dev/null 2>&1; [ $? -le 1 ] && ok "verify runs after round-trip" || no "verify errored after round-trip"
mkdir -p "$d/.claude/skills/thirdparty"; echo x > "$d/.claude/skills/thirdparty/SKILL.md"
echo x > "$d/.claude/agents/house.md"
$S/install.sh --target "$d" --uninstall >/dev/null 2>&1
[ -f "$d/.claude/skills/thirdparty/SKILL.md" ] && ok "uninstall preserved a third-party skill" || no "uninstall deleted a third-party skill"
[ -f "$d/.claude/agents/house.md" ] && ok "uninstall preserved a house agent" || no "uninstall deleted a house agent"
[ -d "$d/.claude/hooks" ] && no "uninstall left hooks behind" || ok "uninstall removed studio hooks"

# ------------------------------------------------------------- no-UI path
hd "I. No-UI project prunes correctly"
d="$W/noui"; mk "$d" go
$S/install.sh --plan max20x --target "$d" >/dev/null 2>&1
python3 - "$d" <<'PY'
import re,sys,pathlib
p=pathlib.Path(sys.argv[1])/'docs/setup/PROFILE.md'
fix={'Has UI':'no','Source roots':'src','Front-end root':'n/a','Test root':'src','Design token file':'n/a',
 'Dev command':'`true`','Test command (non-watching)':'`true`','Single-test command':'`true`',
 'Format command (fixes)':'`true`','Type-check command':'`true`','Build command':'`true`',
 'Dependency audit command':'`true`'}
out=[]
for line in p.read_text().splitlines():
    m=re.match(r'^\|\s*([^|]+?)\s*\|',line)
    if m and m.group(1) in fix:
        parts=line.split('|'); parts[2]=' %s '%fix[m.group(1)]; line='|'.join(parts)
    out.append(line)
p.write_text('\n'.join(out)+'\n')
PY
$S/configure.sh --target "$d" >/dev/null 2>&1
[ -f "$d/.claude/agents/seo-auditor.md" ] && no "no-UI: seo-auditor survived" || ok "no-UI: UI agents pruned"
[ -f "$d/.claude/rules/frontend.md" ] && no "no-UI: frontend.md survived" || ok "no-UI: frontend rule pruned"
grep -q 'studio:frontend-direction' "$d/CLAUDE.md" && no "no-UI: direction block survived" || ok "no-UI: direction block stripped"
ls "$d"/*.studio.bak >/dev/null 2>&1 && no "no-UI: left a .studio.bak file" || ok "no-UI: no stray backup files"
$S/verify.sh --target "$d" >/dev/null 2>&1 && ok "no-UI: verify passes (pruned items are SKIPs)" || no "no-UI: verify failed"

# --------------------------------------------- CLAUDE.md follows the profile
hd "I1. verify.sh leaves the project's log as it found it"
L="$d/.claude/state/gate-log.tsv"; printf '2026-01-01T00:00:00Z\tgate-check\tBLOCK\tidle\tsrc/probe.ts\tmine\n' > "$L"; cp "$L" "$W/log.before"
$S/verify.sh --target "$d" >/dev/null 2>&1
cmp -s "$L" "$W/log.before" && ok "its probes are not counted as real refusals" || no "its probes are not counted as real refusals"
hd "I2. CLAUDE.md says what the profile says"
d="$W/cmd"; mk "$d" go
$S/install.sh --plan max20x --target "$d" >/dev/null 2>&1
echo '- Dev: a line of mine, `make up` first' >> "$d/CLAUDE.md"
fill "$d"; setf() { awk -v k="| $2 |" -v v="$3" 'index($0, k) == 1 { print k " " v " | |"; next } { print }' "$1" > "$1.t" && mv "$1.t" "$1"; }
PF="$d/docs/setup/PROFILE.md"
setf "$PF" "Build command" '`make a && make b`'; setf "$PF" "Design token file" 'src/t.css'
$S/configure.sh --target "$d" >/dev/null 2>&1
grep -q NEEDS_REVIEW "$d/CLAUDE.md" && no "a confirmed command still reads NEEDS_REVIEW" || ok "confirmed commands reach CLAUDE.md"
grep -qF -- '- Build: `make a && make b`   Dependency audit: `true`' "$d/CLAUDE.md" && ok "with & kept as it is" || no "with & kept as it is"
grep -qF -- '- Design tokens: `src/t.css` ' "$d/CLAUDE.md" && ok "and the text after a value kept" || no "and the text after a value kept"
setf "$PF" "Build command" '`make c`'; $S/configure.sh --target "$d" --dry-run >/dev/null 2>&1
grep -qF 'make a && make b' "$d/CLAUDE.md" && ok "--dry-run leaves it alone" || no "--dry-run leaves it alone"
$S/configure.sh --target "$d" >/dev/null 2>&1
grep -qF -- '- Build: `make c` ' "$d/CLAUDE.md" && ok "a later profile change reaches it too" || no "a later profile change reaches it too"
grep -qF 'a line of mine, `make up` first' "$d/CLAUDE.md" && ok "a line somebody wrote is untouched" || no "a line somebody wrote is untouched"
grep -q "OLD source roots" <<<"$($S/configure.sh --target "$d" 2>&1)" && no "no warning while the hooks match" || ok "no warning while the hooks match"
mkdir -p "$d/lib"; setf "$PF" "Source roots" 'src, lib'
grep -q "OLD source roots" <<<"$($S/configure.sh --target "$d" 2>&1)" && ok "changed source roots the hooks do not have are said out loud" || no "changed source roots the hooks do not have are said out loud"
$S/install.sh --target "$d" --force >/dev/null 2>&1
grep -q "OLD source roots" <<<"$($S/configure.sh --target "$d" 2>&1)" && no "and the advice it gives works" || ok "and the advice it gives works"
printf '# Mine\n- Dev: `make dev`\n- Source: `lib`\n' > "$d/CLAUDE.md"; cp "$d/CLAUDE.md" "$W/mine.md"
$S/configure.sh --target "$d" >/dev/null 2>&1
cmp -s "$d/CLAUDE.md" "$W/mine.md" && ok "and so is a CLAUDE.md that is not ours" || no "and so is a CLAUDE.md that is not ours"

# ---------------------------------------------------------------- reports
hd "J. Report scripts run standalone"
d="$W/node"
for s in structure docs_audit; do
  python3 "$S/templates/skills/studio-report/scripts/$s.py" "$d" "$W/rep" >/dev/null 2>&1 \
    && ok "$s.py runs and writes JSON" || no "$s.py failed"
done
python3 "$S/templates/skills/studio-report/scripts/tokens.py" 2099-01 "$W/rep" >/dev/null 2>&1 \
  && ok "tokens.py handles a period with no data" || no "tokens.py failed on empty period"
for j in "$W/rep"/*.json; do jq empty "$j" 2>/dev/null || no "invalid JSON: $j"; done
ok "all report JSON is valid"

printf '\n\033[1m%d ok, %d failed' "$P" "$F"
[ "$S_" -gt 0 ] && printf ', %d skipped' "$S_"
printf '\033[0m\n'
[ "$S_" -gt 0 ] && printf '\033[33mSkipped cases could not be STAGED on this platform. They are not passes.\033[0m\n'
[ "$F" -gt 0 ] && exit 1; exit 0
