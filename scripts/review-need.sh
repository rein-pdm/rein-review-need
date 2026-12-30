#!/usr/bin/env bash
# Print {"need": true|false, "class": "version-only"|"small-fix"|"code"}: does
# the pull request need a code review? The one rule, so no other program keeps
# a copy.
#   version-only  package.json changes only its "version" line (one line out,
#                 one line in).
#   small-fix     at most 2 files and 10 changed lines, and each file is a
#                 .md or .mdx file, has only comment lines changed, or is
#                 package.json with only its "version" line changed (the
#                 pin PR after a version bump).
#   code          anything else.
# A version-only or small-fix change needs no review when its author is
# trusted: the authenticated user, or an owner, member or collaborator. An
# untrusted author always needs one. This skips the review only: CI, gates,
# change requests and open threads are other programs' concern.
# With a <reviewed-sha> (not "-"), only the change from that sha to the
# current head is classified, so a small push after an approval keeps it. A
# reviewed sha that is not an ancestor of the head is a code change; so is a
# delta that merges the base in (it lists many files).
# Any failed step (gh, jq, tr) exits nonzero with no stdout (fail closed), so a
# caller never reads a guess.
# shortcut: the delta is judged on the PR author, not on each commit author.
# shortcut: a comment line is read by its first characters in any file type.
set -euo pipefail
# The run code that each message carries (same as run-code.sh of the
# error-monitoring program; inlined so this package stands alone). Each step
# calls `begin` with its name in plain words and what to check when it fails;
# on a failure the EXIT trap prints both, and the run code.
run_code=${CLAUDE_CODE_SESSION_ID:-$(date -u +%Y%m%dT%H%M%SZ 2>/dev/null || echo no-date)-$$}
begin() { step=$1 hint=$2; }
begin "finish the review check" "Then run again."
gh_hint="Check that gh is installed and signed in (gh auth login). For another GitHub or network error, run again later."
jq_hint="Check that jq is installed and works (jq --version), then run again."
tr_hint="Check that the tr command works, then run again."
# Only usage_error is quiet: its own message already says what is wrong.
usage=
on_exit() {
  local rc=$?
  [[ $rc -ne 0 && -z "$usage" ]] || return 0
  echo "review-need: could not ${step}. The step failed with exit $rc. First read the error above. ${hint} Run code: $run_code" >&2
}
trap on_exit EXIT

# Say what is wrong with an argument and how to call the script, then exit 2.
usage_error() {
  usage=1
  echo "review-need: $1 Usage: review-need.sh <pr-url | owner/repo#N> [<reviewed-sha>]. Run code: $run_code" >&2 || true
  exit 2
}

url_re='^https://github\.com/([^/]+)/([^/]+)/pull/([0-9]+)/?$'
short_re='^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#([0-9]+)$'
[[ -n "${1:-}" ]] || usage_error "the pull request link is missing."
if ! [[ "$1" =~ $url_re || "$1" =~ $short_re ]]; then
  usage_error "'$1' is not a pull request link such as https://github.com/owner/repo/pull/7 or owner/repo#7."
fi
api="repos/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
number=${BASH_REMATCH[3]}
reviewed="${2:--}"
if [[ "$reviewed" != - ]]; then
  [[ "$reviewed" =~ ^[0-9a-f]+$ ]] \
    || usage_error "the reviewed sha '$reviewed' has characters other than 0-9 and a-f (lower case). Give a commit sha, or - for the whole PR."
  [[ ${#reviewed} -ge 7 && ${#reviewed} -le 40 ]] \
    || usage_error "the reviewed sha '$reviewed' has ${#reviewed} characters, but it needs 7 to 40. Give a commit sha, or - for the whole PR."
fi

# gh with one retry after a wait, for a transient error. Only the output of the
# call that worked is printed: a failed call can print an error body or some
# pages first. The error of each failed call stays on stderr, so it is never
# lost. set -e is off inside $(...), so each failure is passed on here.
gh_api() {
  local out rc wait=${GH_RETRY_SLEEP:-15}
  if ! out="$(gh api "$@")"; then
    echo "review-need: a GitHub call failed with the error above. Trying once more after $wait seconds. Run code: $run_code" >&2 || true
    sleep "$wait" || {
      rc=$?
      echo "review-need: the wait before the second try failed, so there was no second try. If GH_RETRY_SLEEP is set (now '$wait'), it must be a number of seconds. Run code: $run_code" >&2 || true
      return "$rc"
    }
    out="$(gh api "$@")" || return
  fi
  printf '%s\n' "$out"
}

begin "read the pull request from GitHub" \
  "HTTP 404 means that GitHub has no pull request at '$1', or that the signed-in user cannot read it. $gh_hint"
pr="$(gh_api "$api/pulls/$number" \
  --jq '[.head.sha, .user.login, .author_association, .changed_files] | @tsv')"
IFS=$'\t' read -r head author assoc count <<<"$pr"
begin "read the signed-in GitHub user" "$gh_hint"
me="$(gh_api user --jq '.login')"
begin "read the login of the signed-in GitHub user" "$tr_hint"
me="$(tr '[:upper:]' '[:lower:]' <<<"$me")"

delta=no
begin "read the changed files from GitHub" "$gh_hint"
if [[ "$reviewed" == - ]]; then
  lines="$(gh_api --paginate "$api/pulls/$number/files" --jq '.[] | tojson')"
else
  delta=yes
  cmp="$api/compare/$reviewed...$head"
  begin "compare the reviewed commit $reviewed with the head $head" \
    "HTTP 404 can mean that GitHub does not know the reviewed sha '$reviewed' in ${api#repos/}, or that this commit and the head have no common history. Give another commit sha, or - for the whole PR. $gh_hint"
  status="$(gh_api "$cmp" --jq '.status')"
  lines="$(gh_api --paginate "$cmp" --jq '.files[] | tojson')"
fi
begin "read the changed files as JSON" "$jq_hint"
files="$(jq -s . <<<"$lines")"

rules='
def version_line: test("^\\s*\"version\":\\s*\"[^\"]+\",?\\s*$");
def changed($sign): [.patch // "" | split("\n")[] | select(startswith($sign))
  | .[1:]];
def one_version($sign):
  changed($sign) | (length == 1 and (.[0] | version_line));
def comment_line:
  test("^\\s*(//|/\\*|\\*/|\\*( |$)|#([^!]|$)|--( |$)|<!--|-->)");
def doc_name: test("\\.(md|mdx)$"; "i");
def comment_only:
  .status != "renamed" and ((.patch // "") | length > 0)
  and ([.patch | split("\n")[] | select(startswith("+") or startswith("-"))
    | .[1:]] | all(.[]; comment_line or test("^\\s*$")));
def version_file:
  .filename == "package.json" and .additions == 1 and .deletions == 1
  and one_version("-") and one_version("+");
def small_file: ((.filename | doc_name)
    and ((.previous_filename // .filename) | doc_name)) or comment_only
  or version_file;
def lines: [.[] | .additions + .deletions] | add;
if length == 1 and (.[0] | .filename == "package.json"
  and .additions == 1 and .deletions == 1
  and one_version("-") and one_version("+")) then "version-only"
elif length >= 1 and length <= 2 and lines <= 10 and all(.[]; small_file)
  and ([.[] | select(version_file)] | length) <= 1
  then "small-fix"
else "code" end'
begin "classify the changed files" "$jq_hint"
class="$(jq -r "$rules" <<<"$files")"
# An empty delta changes nothing, so it is a small fix. A whole PR whose file
# list is not complete, or a delta that is not ahead of the reviewed sha, is
# code.
# Each command below is a bare assignment: set -e ignores a failure inside [[ ]].
begin "count the changed files" "$jq_hint"
actual="$(jq length <<<"$files")"
if [[ "$delta" == yes ]]; then
  [[ "$status" == ahead || "$status" == identical ]] || class=code
  [[ "$files" != '[]' || "$status" != identical ]] || class=small-fix
elif [[ "$actual" != "$count" ]]; then
  class=code
fi

begin "read the login of the pull request author" "$tr_hint"
author_login="$(tr '[:upper:]' '[:lower:]' <<<"$author")"
need=true
if [[ "$class" != code ]] \
  && [[ "$author_login" == "$me" \
    || "$assoc" =~ ^(OWNER|MEMBER|COLLABORATOR)$ ]]; then
  need=false
fi
begin "print the answer" \
  "Check that the standard output is open and that its disk is not full, then run again."
printf '{"need":%s,"class":"%s"}\n' "$need" "$class"
