#!/bin/sh
# Run review-need.sh offline, against a stub gh that serves JSON fixtures.
# It checks each class, trust, the delta mode, usage and fail-closed.
cd "$(dirname "$0")/.." || exit 1
root=$(pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/fx" || exit 1
FX=$tmp/fx
export FX STUB_FAIL= STUB_ERR= GH_RETRY_SLEEP=0
PATH=$tmp/bin:$PATH
export PATH

# The stub gh api: map the endpoint to a fixture, then apply --jq to it.
cat > "$tmp/bin/gh" <<'STUB'
#!/bin/sh
[ "$1" = api ] || exit 1
shift
ep= filter=
while [ "$#" -gt 0 ]; do
  case $1 in
    --paginate) ;;
    --jq) filter=$2; shift ;;
    repos/*|user) ep=$1 ;;
  esac
  shift
done
case $ep in
  */pulls/*/files) f=files ;;
  */pulls/*) f=pr ;;
  */compare/*) f=compare ;;
  user) f=user ;;
  *) echo "stub: no fixture for $ep" >&2; exit 1 ;;
esac
[ "$STUB_FAIL" = "$f" ] && { echo "gh: ${STUB_ERR:-Server Error (HTTP 500)}" >&2; exit 1; }
jq -r "$filter" < "$FX/$f.json"
STUB
chmod +x "$tmp/bin/gh" || exit 1

URL=https://github.com/acme/app/pull/7
fail=0
printf '{"login":"Bot"}\n' > "$FX/user.json"

# file <name> <additions> <deletions> <patch> [status] [previous]
file() {
  jq -nc --arg f "$1" --argjson a "$2" --argjson d "$3" --arg p "$4" \
    --arg s "${5:-modified}" --arg o "${6:-$1}" \
    '{filename: $f, previous_filename: $o, status: $s, additions: $a,
      deletions: $d, patch: $p}'
}

# scene <files array> [author] [association] [changed_files]
scene() {
  n=${4:-$(printf '%s' "$1" | jq length)}
  printf '{"head":{"sha":"abc1234"},"user":{"login":"%s"},
  "author_association":"%s","changed_files":%s}\n' \
    "${2:-Bot}" "${3:-NONE}" "$n" > "$FX/pr.json"
  printf '%s\n' "$1" > "$FX/files.json"
}

# delta <status> <files array>: the compare of the reviewed sha to the head.
delta() {
  jq -nc --arg s "$1" --argjson f "$2" '{status: $s, files: $f}' \
    > "$FX/compare.json"
}

# expect <want JSON> <name> [reviewed sha]
expect() {
  if [ -n "${3:-}" ]; then
    got=$(bash "$root/scripts/review-need.sh" "$URL" "$3" 2>/dev/null)
  else
    got=$(bash "$root/scripts/review-need.sh" "$URL" 2>/dev/null)
  fi
  if [ "$got" = "$1" ]; then echo "ok   $2"; else
    echo "FAIL $2: want $1, got $got"; fail=1; fi
}

V=$(file package.json 1 1 '@@ -3 +3 @@
-  "version": "0.1.0",
+  "version": "0.1.1",')
scene "[$V]"
expect '{"need":false,"class":"version-only"}' "own version-only PR"
scene "[$V]" stranger NONE
expect '{"need":true,"class":"version-only"}' "stranger version-only PR"
scene "[$V]" stranger COLLABORATOR
expect '{"need":false,"class":"version-only"}' "collaborator version-only PR"
scene "[$(file package.json 1 1 '@@ -5 +5 @@
-  "name": "a",
+  "name": "b",')]"
expect '{"need":true,"class":"code"}' "package.json other line is code"
scene "[$V]" Bot OWNER 3
expect '{"need":true,"class":"code"}' "incomplete file list is code"

M=$(file README.md 1 1 '@@ -1 +1 @@
-old
+new')
scene "[$M]"
expect '{"need":false,"class":"small-fix"}' "one README line"
scene "[$M]" stranger NONE
expect '{"need":true,"class":"small-fix"}' "stranger small fix needs review"
scene "[$(file README.md 6 5 '@@ -1 +1 @@
+x')]"
expect '{"need":true,"class":"code"}' "11 changed lines is code"
scene "[$M,$M,$M]"
expect '{"need":true,"class":"code"}' "3 files is code"
scene "[$M,$(file docs/a.mdx 1 0 '@@ -1 +1 @@
+x')]"
expect '{"need":false,"class":"small-fix"}' "two doc files"
scene "[$(file main.rein 1 1 '@@ -1 +1 @@
-// old note
+// new note')]"
expect '{"need":false,"class":"small-fix"}' "comment-only lines"
scene "[$(file run.sh 1 1 '@@ -1 +1 @@
-#!/bin/sh
+#!/bin/bash')]"
expect '{"need":true,"class":"code"}' "shebang change is code"
scene "[$(file main.rein 2 0 '@@ -1 +1 @@
+// note
+const x = 1;')]"
expect '{"need":true,"class":"code"}' "comment plus code is code"
scene "[$(file note.txt 1 1 '@@ -1 +1 @@
-a
+b' renamed old.md)]"
expect '{"need":true,"class":"code"}' "a file renamed from non-doc is code"
scene "[$(file img.png 0 0 '')]"
expect '{"need":true,"class":"code"}' "no patch is code"

# A README line plus the version line: the pin PR after bump-at-merge.
scene "[$M,$V]"
expect '{"need":false,"class":"small-fix"}' "README plus version line"
scene "[$M,$V]" stranger NONE
expect '{"need":true,"class":"small-fix"}' "stranger README plus version line"
scene "[$M,$(file package.json 1 1 '@@ -5 +5 @@
-  "name": "a",
+  "name": "b",')]"
expect '{"need":true,"class":"code"}' "README plus other package.json line"
scene "[$M,$V,$(file a.md 1 1 '@@ -1 +1 @@
-a
+b')]"
expect '{"need":true,"class":"code"}' "README, version and a third file"
scene "[$V,$(file sub/package.json 1 1 '@@ -3 +3 @@
-  "version": "0.1.0",
+  "version": "0.1.1",')]"
expect '{"need":true,"class":"code"}' "two version files are code"

# Delta mode: the earlier approval holds over a small delta.
scene "[$(file a.sh 9 9 'x'),$M,$M]"
delta ahead "[$M]"
expect '{"need":false,"class":"small-fix"}' "small delta keeps approval" abc0001
delta ahead "[$V]"
expect '{"need":false,"class":"version-only"}' "version delta keeps approval" abc0001
delta ahead "[$M,$V]"
expect '{"need":false,"class":"small-fix"}' "README plus version delta" abc0001
delta ahead "[$(file a.sh 1 1 '@@ -1 +1 @@
-a
+b')]"
expect '{"need":true,"class":"code"}' "code delta needs review" abc0001
delta diverged "[$M]"
expect '{"need":true,"class":"code"}' "diverged delta is code" abc0001
delta identical '[]'
expect '{"need":false,"class":"small-fix"}' "same head: nothing to review" abc0001
scene "[$M]" stranger NONE
delta ahead "[$M]"
expect '{"need":true,"class":"small-fix"}' "stranger delta needs review" abc0001
expect '{"need":true,"class":"small-fix"}' "- means the whole PR" -

# Fail closed: an API error prints nothing and exits nonzero.
scene "[$M]"
for f in pr files user compare; do
  if [ "$f" = files ]; then
    out=$(STUB_FAIL=$f bash scripts/review-need.sh "$URL" 2>/dev/null)
  else
    out=$(STUB_FAIL=$f bash scripts/review-need.sh "$URL" abc0001 2>/dev/null)
  fi
  rc=$?
  if [ $rc -ne 0 ] && [ -z "$out" ]; then echo "ok   $f error fails closed"
  else echo "FAIL $f error: rc=$rc out=$out"; fail=1; fi
done

out=$(bash scripts/review-need.sh nope 2>/dev/null)
rc=$?
if [ $rc -eq 2 ] && [ -z "$out" ]; then echo "ok   usage exits 2"
else echo "FAIL usage: rc=$rc"; fail=1; fi

# says <name> <want rc> <want text> [args]: the run prints no answer, exits
# with that code, and its error output has the text and the run code.
says() {
  name=$1 want=$2 text=$3
  shift 3
  out=$(bash "$root/scripts/review-need.sh" "$@" 2>"$tmp/err")
  rc=$?
  err=$(cat "$tmp/err")
  case $err in
    *"$text"*"Run code: "*) said=yes ;;
    *) said=no ;;
  esac
  if [ "$rc" -eq "$want" ] && [ -z "$out" ] && [ $said = yes ]; then
    echo "ok   $name"
  else echo "FAIL $name: rc=$rc out=$out err=$err"; fail=1; fi
}

# Each usage message says what is wrong.
says "no link" 2 "the pull request link is missing."
says "not a PR link" 2 "'nope' is not a pull request link" nope
says "sha with other characters" 2 "'xyz1234' has characters other than" "$URL" xyz1234
says "short sha" 2 "has 6 characters, but it needs 7 to 40" "$URL" abc123
says "long sha" 2 "has 41 characters, but it needs 7 to 40" "$URL" \
  aaaaaaaaaabbbbbbbbbbccccccccccdddddddddde

# A lasting error: the message points to the error above before a new run.
STUB_FAIL=pr
says "gh error comes first" 1 "HTTP 500" "$URL"
says "read the error first" 1 "First read the error above" "$URL"

# The hint fits the step that failed.
STUB_ERR="Not Found (HTTP 404)"
says "unknown PR: the hint names the link" 1 \
  "First read the error above. HTTP 404 means that GitHub has no pull request at '$URL'" "$URL"
STUB_FAIL=compare
says "unknown reviewed sha: the hint names the sha" 1 \
  "First read the error above. HTTP 404 can mean that GitHub does not know the reviewed sha 'abc0001' in acme/app" "$URL" abc0001
case $err in
  *"no pull request at"*) echo "FAIL unknown sha blames the link: $err"; fail=1 ;;
  *) echo "ok   unknown reviewed sha: the PR link is not blamed" ;;
esac
STUB_ERR="No common ancestor between abc0001 and abc1234. (HTTP 404)"
says "no common history: the hint names this cause too" 1 \
  "or that this commit and the head have no common history. Give another commit sha, or - for the whole PR." "$URL" abc0001
STUB_ERR=
for f in user files; do
  STUB_FAIL=$f
  says "$f failure: the hint is about gh" 1 \
    "First read the error above. Check that gh is installed and signed in" "$URL"
done
STUB_FAIL=

# Stubs in their own folders, put first on PATH for one case each.
OLDPATH=$PATH
REAL_JQ=$(command -v jq) REAL_TR=$(command -v tr) REAL_GH=$tmp/bin/gh
export REAL_JQ REAL_TR REAL_GH
mkdir "$tmp/jq" "$tmp/tr" "$tmp/gh" "$tmp/date" || exit 1

# Every jq step of the script: a failure stops it and names the step.
cat > "$tmp/jq/jq" <<'STUB'
#!/bin/sh
case "$1 $2" in "$JQ_FAIL"*) echo "jq: stub error" >&2; exit 5 ;; esac
exec "$REAL_JQ" "$@"
STUB
# tr fails only on the login in TR_FAIL.
cat > "$tmp/tr/tr" <<'STUB'
#!/bin/sh
in=$(cat)
[ "$in" = "$TR_FAIL" ] && { echo "tr: stub error" >&2; exit 4; }
printf '%s\n' "$in" | "$REAL_TR" "$@"
STUB
# gh fails once with an error body on stdout, then works.
cat > "$tmp/gh/gh" <<'STUB'
#!/bin/sh
[ -e "$FX/failed" ] || { : > "$FX/failed"; echo '{"message":"Bad"}'
  echo "gh: first call (HTTP 502)" >&2; exit 1; }
exec "$REAL_GH" "$@"
STUB
printf '#!/bin/sh\nexit 1\n' > "$tmp/date/date"
chmod +x "$tmp/jq/jq" "$tmp/tr/tr" "$tmp/gh/gh" "$tmp/date/date" || exit 1

PATH=$tmp/jq:$OLDPATH
export JQ_FAIL
JQ_FAIL="-s ."
says "jq file list failure" 5 "could not read the changed files as JSON." "$URL"
JQ_FAIL="-r 
def version_line"
says "jq classify failure" 5 "could not classify the changed files." "$URL"
says "jq failure: the hint is about jq" 5 "First read the error above. Check that jq is installed" "$URL"
JQ_FAIL="length"
says "jq count failure" 5 "could not count the changed files." "$URL"

PATH=$tmp/tr:$OLDPATH
export TR_FAIL=Author
scene "[$M]" Author OWNER
says "tr failure on the author" 4 "could not read the login of the pull request author." "$URL"
says "tr failure: the hint is about tr" 4 "First read the error above. Check that the tr command works" "$URL"
scene "[$M]"
TR_FAIL=Bot
says "tr failure on the signed-in user" 4 "could not read the login of the signed-in GitHub user. The step failed with exit 4. First read the error above. Check that the tr command works" "$URL"

PATH=$tmp/gh:$OLDPATH
expect '{"need":false,"class":"small-fix"}' "a failed first gh call leaves no output"

# The first error is printed when the second try works, and when the wait fails.
rm -f "$FX/failed"
err=$(bash scripts/review-need.sh "$URL" 2>&1 >/dev/null)
case $err in
  *"could not "*) echo "FAIL retry that works: $err"; fail=1 ;;
  *"HTTP 502"*"Trying once more"*"Run code: "*) echo "ok   a failed first gh call is reported" ;;
  *) echo "FAIL first gh error: $err"; fail=1 ;;
esac
GH_RETRY_SLEEP=bad
rm -f "$FX/failed"
says "a failed wait keeps the first gh error" 1 "HTTP 502" "$URL"
rm -f "$FX/failed"
says "a failed wait names the wait" 1 "If GH_RETRY_SLEEP is set (now 'bad')" "$URL"

PATH=$OLDPATH
STUB_FAIL=pr
says "a failed wait stops the script" 1 "could not read the pull request from GitHub." "$URL"
STUB_FAIL= GH_RETRY_SLEEP=0

PATH=$tmp/date:$OLDPATH
session=${CLAUDE_CODE_SESSION_ID:-}
unset CLAUDE_CODE_SESSION_ID
err=$(bash scripts/review-need.sh nope 2>&1)
case $err in
  *"Run code: no-date-"*) echo "ok   a date failure keeps a run code" ;;
  *) echo "FAIL date failure: $err"; fail=1 ;;
esac
[ -z "$session" ] || export CLAUDE_CODE_SESSION_ID="$session"
PATH=$OLDPATH

# A failing jq step exits nonzero and names the step and the run code.
printf '#!/bin/sh\nexit 3\n' > "$tmp/bin/jq"; chmod +x "$tmp/bin/jq"
err=$(bash scripts/review-need.sh "$URL" 2>&1 >/dev/null)
rm -f "$tmp/bin/jq"
case $err in
  *"review-need: could not "*"The step failed with exit 3"*"Run code: "*) echo "ok   jq failure says what could not be done" ;;
  *) echo "FAIL jq failure: $err"; fail=1 ;;
esac
# A failing step that exits 2 is not a usage error: it still names the step and the run code.
printf '#!/bin/sh\nexit 2\n' > "$tmp/bin/jq"; chmod +x "$tmp/bin/jq"
err=$(bash scripts/review-need.sh "$URL" 2>&1 >/dev/null)
rc=$?
rm -f "$tmp/bin/jq"
case $err in
  *"review-need: could not "*"The step failed with exit 2"*"Run code: "*) echo "ok   jq exit 2 says what could not be done" ;;
  *) echo "FAIL jq exit 2: rc=$rc err=$err"; fail=1 ;;
esac

# A usage error stays a single line: no step message after it.
err=$(bash scripts/review-need.sh nope 2>&1 >/dev/null)
case $err in
  *"could not "*) echo "FAIL usage is quiet: $err"; fail=1 ;;
  *) echo "ok   usage stays quiet" ;;
esac

# A failed write of the answer names that step, not the one before it.
err=$(bash scripts/review-need.sh "$URL" 2>&1 >&-)
case $err in
  *"review-need: could not print the answer."*"standard output is open"*"Run code: "*) echo "ok   write failure names its step" ;;
  *) echo "FAIL write failure: $err"; fail=1 ;;
esac
exit $fail
