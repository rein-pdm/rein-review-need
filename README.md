# review-need

A [Rein](https://github.com/tupe12334/rein) program. It answers one question: does this pull request need a code review?

It is the one place for that rule. Other programs read its answer and keep no copy of the rule.

## Install

```sh
rein install -g github:tupe12334/rein-review-need#v0.1.4
```

## Answer

One JSON line:

```json
{"need": false, "class": "small-fix"}
```

| Class | The change | Needs a review |
| --- | --- | --- |
| `version-only` | `package.json` changes only its `"version"` line. | Only from an untrusted author. |
| `small-fix` | At most 2 files and 10 changed lines. Each file is a `.md` or `.mdx` file, has only comment lines changed, or is `package.json` with only its `"version"` line changed (one such file at most, as in a README pin PR after a version bump). | Only from an untrusted author. |
| `code` | Anything else. | Always. |

A trusted author is the authenticated GitHub user, or an owner, member or collaborator of the repository.

The answer skips the review only. CI, gates, change requests and open review threads still hold; other programs check them.

When the script fails, `main` adds the reason to its answer. `error` is `usage` (the inputs are wrong) or `failed` (anything else), and `cause` holds the error output and the run code:

```json
{"need":true,"class":"code","error":"failed","cause":"review-need.sh failed with exit 1. Run code: 20260102T030405Z-42"}
```

## Delta mode

Give the head sha an earlier review approved. Only the change from that sha to the current head is classified. A small push after an approval is a `small-fix` or `version-only` delta, so the earlier approval still counts and no new review round starts.

A reviewed sha that is not an ancestor of the head, or a delta that merges the base in, is `code`. The same sha as the head changes nothing, so it needs no review.

## Use

From a program, with a call with return. Pass `-` as `reviewed` for the whole PR:

```ts
import { main as review_need } from "review-need";

const r = await review_need(pr=pr, reviewed="-");
```

The last text of `main` is the JSON line.

From a script, or a program that runs bash, use the one script in the folder where review-need is installed:

```sh
P="$(readlink -f ~/.config/rein/programs/npm/node_modules/review-need)"
bash "$P/scripts/review-need.sh" <pr-url | owner/repo#N> [<reviewed-sha>]
```

## Fail closed

The script exits nonzero and prints nothing when the GitHub API fails, so a caller never reads a guess. `main` answers `{"need": true, "class": "code"}` in that case: an unreadable PR is reviewed.

## Test

```sh
sh scripts/test.sh
```

## License

[PolyForm Shield 1.0.0](LICENSE).
