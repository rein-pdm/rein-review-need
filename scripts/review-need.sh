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
# Any API error exits nonzero with no stdout (fail closed).
# shortcut: the delta is judged on the PR author, not on each commit author.
# shortcut: a comment line is read by its first characters in any file type.
set -euo pipefail
# The run code that each failure message carries (same as run-code.sh of the
# error-monitoring program; inlined so this package stands alone).
run_code=${CLAUDE_CODE_SESSION_ID:-$(date -u +%Y%m%dT%H%M%SZ)-$$}

url_re='^https://github\.com/([^/]+)/([^/]+)/pull/([0-9]+)/?$'
short_re='^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)#([0-9]+)$'
if ! [[ "${1:-}" =~ $url_re || "${1:-}" =~ $short_re ]]; then
  echo "usage: review-need.sh <pr-url | owner/repo#N> [<reviewed-sha>]" >&2
  exit 2
fi
api="repos/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
number=${BASH_REMATCH[3]}
reviewed="${2:--}"
if [[ "$reviewed" != - && ! "$reviewed" =~ ^[0-9a-f]{7,40}$ ]]; then
  echo "usage: reviewed sha must be hex or -" >&2
  exit 2
fi

# gh with one retry after a wait, for a transient error. gh writes the error
# body to stdout, so only the output of a call that succeeded is passed on.
gh_api() {
  local out
  if ! out="$(gh api "$@" 2>/dev/null)"; then
    sleep "${GH_RETRY_SLEEP:-15}"
    if ! out="$(gh api "$@")"; then
      echo "review-need: failed twice: gh api $1 ${2:-}. Read the gh error" \
        "above, then run review-need.sh again. Run code: $run_code" >&2
      return 1
    fi
  fi
  printf '%s\n' "$out"
}

pr="$(gh_api "$api/pulls/$number" \
  --jq '[.head.sha, .user.login, .author_association, .changed_files] | @tsv')"
IFS=$'\t' read -r head author assoc count <<<"$pr"
me="$(gh_api user --jq '.login' | tr '[:upper:]' '[:lower:]')"

delta=no
if [[ "$reviewed" == - ]]; then
  lines="$(gh_api --paginate "$api/pulls/$number/files" --jq '.[] | tojson')"
else
  delta=yes
  cmp="$api/compare/$reviewed...$head"
  status="$(gh_api "$cmp" --jq '.status')"
  lines="$(gh_api --paginate "$cmp" --jq '.files[] | tojson')"
fi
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
class="$(jq -r "$rules" <<<"$files")"
# An empty delta changes nothing, so it is a small fix. A whole PR whose file
# list is not complete, or a delta that is not ahead of the reviewed sha, is
# code.
if [[ "$delta" == yes ]]; then
  [[ "$status" == ahead || "$status" == identical ]] || class=code
  [[ "$files" != '[]' || "$status" != identical ]] || class=small-fix
elif [[ "$(jq length <<<"$files")" != "$count" ]]; then
  class=code
fi

need=true
if [[ "$class" != code ]] \
  && [[ "$(tr '[:upper:]' '[:lower:]' <<<"$author")" == "$me" \
    || "$assoc" =~ ^(OWNER|MEMBER|COLLABORATOR)$ ]]; then
  need=false
fi
printf '{"need":%s,"class":"%s"}\n' "$need" "$class"
