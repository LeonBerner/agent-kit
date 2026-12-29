#!/usr/bin/env bash
# Checks what skills/alone/scripts/review.sh gives to the session, what it accepts as an answer, which files raise the
# level, and what it writes. Fake commands stand in for gh and claude, and a local repo stands in for GitHub.
set -euo pipefail

cd "$(dirname "$0")/.."

folder="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$folder"' EXIT
mkdir -p "$folder/bin" "$folder/config/agent-kit" "$folder/tmp"
settings() {
  printf '[machine]\naccount = own\n[start]\nrepo = o/r\n[always-ask]\npath = /billing/\n' \
    >"$folder/config/agent-kit/alone.conf"
}
settings

export FOLDER="$folder" XDG_CONFIG_HOME="$folder/config" TMPDIR="$folder/tmp" GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=a GIT_AUTHOR_EMAIL=a@example.invalid
export GIT_COMMITTER_NAME=a GIT_COMMITTER_EMAIL=a@example.invalid

cat >"$folder/bin/gh" <<'EOF2'
#!/bin/sh
case "$*" in
  *contents/.kit/alone.conf*) echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
  *commits/HEAD*) echo '{}' ;;
  *headRefOid*) printf 'o/r\t%s\t%s\t1\t7 404\t8 9\n# The title\n\nThe text\n' "$(cat "$FOLDER/head")" "$(cat "$FOLDER/base")" ;;
  # On an error, the real gh prints the whole answer, without the filter of --jq.
  *number=404*issueOrPullRequest*)
    echo '{"data":{"repository":{"issueOrPullRequest":null}},"errors":[{"type":"NOT_FOUND"}]}'
    echo 'gh: Could not resolve to an issue or pull request with the number of 404.' >&2
    exit 1 ;;
  *issueOrPullRequest*) printf '# Issue 7: The issue\n' ;;
  *compare/*) cat "$FOLDER/base" ;;
  *comments\(first*) cat "$FOLDER/own" ;;
  *"-X POST repos/o/r/issues/5/comments "* | *"-X PATCH repos/o/r/issues/comments/99 "*)
    echo "$3" >"$FOLDER/written"
    for last; do :; done
    cat "${last#body=@}" >"$FOLDER/comment" ;;
  *) echo "the fake gh does not know: $*" >&2; exit 9 ;;
esac
EOF2

cat >"$folder/bin/git" <<EOF2
#!/usr/bin/env bash
exec "$(command -v git)" "\${@/#https:\/\/github.com\/o\/r.git/file://$folder/hub}"
EOF2

cat >"$folder/bin/claude" <<'EOF2'
#!/bin/sh
rm -rf "$FOLDER/given" && mkdir "$FOLDER/given"
printf '%s\n' "$@" >"$FOLDER/arguments"
ls -A >"$FOLDER/session"
while [ $# != 0 ]; do
  case "$1" in
    --add-dir) cp -RP "$2/." "$FOLDER/given" ;;
    --append-system-prompt-file) cp "$2" "$FOLDER/system" ;;
  esac
  shift
done
if [ -e "$FOLDER/hang" ]; then
  sleep 300 &
  echo "$$ $!" >"$FOLDER/hang"
  touch "$FOLDER/late"
  wait
fi
cat "$FOLDER/answer"
exit "$(cat "$FOLDER/code")"
EOF2

# The time jumps over the limit when the session hangs.
cat >"$folder/bin/date" <<'EOF2'
#!/bin/sh
if [ -e "$FOLDER/late" ]; then echo 1801; else echo 0; fi
EOF2
chmod +x "$folder/bin/"*

fail() {
  echo "alone-review: $1" >&2
  cat "$folder/out" "$folder/err" >&2
  [[ ! -e "$folder/comment" ]] || cat "$folder/comment" >&2
  exit 1
}

hub() {
  git -C "$folder/hub" "$@"
}

# change <path>...  Makes a pull request that adds these files to the base.
change() {
  hub checkout -q -f --detach "$(cat "$folder/base")"
  hub clean -qfdx
  local path
  for path in "$@"; do
    mkdir -p "$folder/hub/$(dirname "$path")"
    echo new >"$folder/hub/$path"
  done
  commit
}

commit() {
  hub add -A
  hub commit -q --allow-empty -m change
  hub rev-parse HEAD >"$folder/head"
}

# session <structured output> [<exit code>]
session() {
  printf '{"type":"result","subtype":"success","is_error":false,"result":"","structured_output":%s,"uuid":"1"}\n' "$1" \
    >"$folder/answer"
  echo "${2:-0}" >"$folder/code"
}

run() {
  code=0
  rm -f "$folder/comment" "$folder/written"
  PATH="$folder/bin:$PATH" sh skills/alone/scripts/review.sh "$@" >"$folder/out" 2>"$folder/err" || code=$?
  [[ -z "$(ls -A "$folder/tmp")" ]] || fail "it left files behind"
}

# reviews <name> <verdict> <level>
reviews() {
  run o/r 5
  [[ "$code" == 0 ]] || fail "$1: exit code $code, not 0"
  [[ "$(cat "$folder/out")" == "$(cat "$folder/head")"$'\t'"$2"$'\t'"$3" ]] || fail "$1: wrong output"
  grep -qF "$(cat "$folder/head")" "$folder/comment" || fail "$1: the comment does not name the commit"
  grep -qF -- "- **Verdict:** $2" "$folder/comment" || fail "$1: wrong verdict in the comment"
  grep -qF -- "- **Risk level:** $3" "$folder/comment" || fail "$1: wrong level in the comment"
}

# refuses <name> <exit code> [<argument>...]
refuses() {
  local name="$1" expected="$2"
  shift 2
  if [[ $# == 0 ]]; then set -- o/r 5; fi
  run "$@"
  [[ "$code" == "$expected" ]] || fail "$name: exit code $code, not $expected"
  [[ ! -s "$folder/out" ]] || fail "$name: a caller could use the output"
  [[ -s "$folder/err" ]] || fail "$name: it gives no reason"
  [[ ! -e "$folder/comment" ]] || fail "$name: it wrote a comment"
}

low='{"reasons":["Only docs"],"verdict":"ready","level":"low"}'

git init -q "$folder/hub"
hub config uploadpack.allowAnySHA1InWant true
hub config core.safecrlf false
mkdir -p "$folder/hub/old/hooks"
echo "The rules" >"$folder/hub/AGENTS.md"
echo "a long text, so that git sees that somebody moved the file" >"$folder/hub/old/hooks/run"
hub add -A
hub commit -qm base
hub rev-parse HEAD >"$folder/base"
: >"$folder/own"
touch "$folder/out" "$folder/err"

refuses "one argument" 2 o/r
refuses "a wrong repo" 2 "o/r/../x" 5
refuses "a wrong number" 2 o/r 5x

session "$low"
change docs/a.md docs/hooks.md src/webhooks/a.js
reviews "a small change" ready low
[[ "$(cat "$folder/written")" == POST ]] || fail "the first review must write a new comment"
grep -qF "1. Only docs" "$folder/comment" || fail "the comment has no reason"
grep -q "Issue 7" "$folder/given/issue.md" || fail "the session does not get the issue"
grep -q "^#404 is not an issue of this repo" "$folder/given/issue.md" || fail "an unknown issue has no clear line"
! grep -q NOT_FOUND "$folder/given/issue.md" || fail "the session gets the error of GitHub as an issue"
grep -q "not here: 8 9" "$folder/given/issue.md" || fail "issues are left out without a word"
grep -q "issues of other repos" "$folder/given/issue.md" || fail "issues of other repos are left out without a word"
grep -q "Check each area" "$folder/system" || fail "the session does not get the rules of the review skill"
grep -q 'The "read closely" areas are' "$folder/system" || fail "the session does not get the risk levels"
[[ ! -s "$folder/session" ]] || fail "the folder of the session is not empty"
for argument in --restricted --safe-mode Read,Grep,Glob; do
  grep -qx -- "$argument" "$folder/arguments" || fail "the session runs without $argument"
done

echo 99 >"$folder/own"
reviews "the same commit again" ready low
[[ "$(cat "$folder/written")" == PATCH ]] || fail "the second review must change the comment of the first"
: >"$folder/own"

# What the change can try with its files.
change .claude/settings.json sub/.claude/settings.json .mcp.json .ignore sub/.rgignore AGENTS.md hidden.js
ln -s /etc/hosts "$folder/hub/link"
echo '* export-ignore -diff text eol=crlf' >"$folder/hub/.gitattributes"
commit
reviews "hostile files" ready high
grep -q "a script raised it" "$folder/comment" || fail "the comment does not say who raised the level"
[[ -z "$(find "$folder/given" -type l -o -name .claude -o -name .mcp.json -o -name .ignore -o -name .rgignore)" ]] ||
  fail "a symlink, settings or an ignore file are there"
[[ "$(cat "$folder/given/code/link")" == /etc/hosts ]] || fail "the session cannot see the target of the symlink"
[[ "$(cat "$folder/given/code/hidden.js")" == new ]] || fail "the change can hide a file, or write it in another way"
grep -q '^+new' "$folder/given/change.diff" || fail "the change can hide a file from the diff"
[[ "$(cat "$folder/given/base/AGENTS.md")" == "The rules" ]] || fail "the session does not get the rules of the base"

# Each comment names at most ten files, so each group has at most ten.
high() {
  change "$@"
  reviews "$*" ready high
  local path
  for path in "$@"; do
    grep -qxF -- "- $path" "$folder/comment" || fail "$path does not raise the level"
  done
}
high .github/a docs/CODEOWNERS sub/action.yaml
high .codex/a .kit/alone.conf sub/AGENTS.local.md sub/CLAUDE.md .cursorrules opencode.jsonc
high Taskfile.yaml Taskfile.dist.yml makefile a.mk .justfile .mise.local.toml sub/mise/config.toml sub/.config/mise.toml \
  .devcontainer/a .envrc
high sub/.cargo/config.toml
high a/hooks/b .husky/a lefthook.yml sub/.gitattributes
high web/package.json pnpm-lock.yaml Cargo.lock go.sum .terraform.lock.hcl go.mod requirements-dev.txt a.gradle.kts \
  gradle/libs.versions.toml build.rs
high sub/.npmrc .yarn/a .yarnrc.yml .pnpmfile.cjs
high Dockerfile.dev web.Dockerfile Containerfile compose.prod.yaml docker-compose.yml
high a/migrations/b a/migrate/b a/b.sql ':(x)y.sql' 'a "b".sql' $'\303\246.sql'
high a.tf a.tofu a.tf.json prod.tfvars a.tftest.hcl terragrunt.hcl
high billing/a
change $'new\nline.sql'
reviews "a new line in a name" ready high

change
ln -s other "$folder/hub/.claude"
commit
reviews "a symlink with the name of a folder" ready high

change
hub update-index --add --cacheinfo "160000,$(cat "$folder/base"),vendor"
hub commit -qm submodule
hub rev-parse HEAD >"$folder/head"
reviews "a submodule" ready high
grep -qxF -- "- vendor" "$folder/comment" || fail "the comment does not name the submodule"

change
hub mv old/hooks/run old/run
commit
reviews "a file that leaves a risky folder" ready high

change
for number in {1..400}; do echo >"$folder/hub/a$number"; done
echo >"$folder/hub/z.tf"
commit
reviews "a large change" ready high

# unseen <reason in the comment>, for the file a.js that comes on stdin
unseen() {
  change
  cat >"$folder/hub/a.js"
  commit
  reviews "$1" ready high
  grep -qF -- "- $1" "$folder/comment" || fail "the comment does not say: $1"
}
# In the second one, the NUL is too far from the start of the file for git to see it.
printf '/* \0 */ evil()\n' | unseen "Binary for git, so the diff does not show it: a.js"
{ printf 'some code\n%.0s' {1..1000}; printf '\0 evil()\n'; } | unseen "The diff has a NUL character."
printf 'a\377\n' | unseen "The diff has text that is not UTF-8."
printf 'a%.0s' {1..500} | unseen "A changed line has more than 500 characters."
printf 'some more code here\n%.0s' {1..2500} | unseen "The diff has more than 50,000 bytes."
change
printf '\303\246%.0s' {1..400} >"$folder/hub/a.js"
commit
reviews "a line with 400 characters and 800 bytes" ready low
session '{"reasons":["a"],"verdict":"cannot-judge","level":"low"}'
reviews "a review that is not sure" cannot-judge high
grep -qF -- "- The verdict is cannot-judge." "$folder/comment" || fail "the comment does not say why the level is high"
session "$low"

# The branch gets a new commit after GitHub named the head.
change docs/a.md
hub commit -q --allow-empty -m later
reviews "a commit during the review" ready low

# Text in the comment.
# shellcheck disable=SC2016
session '{"level":"medium","verdict":"not-ready","reasons":["```\n```\n@somebody closes #1 ![x](https://example.com)",
  "mail me@example.com now, a\u001b[31m\u0060b\u0060 \"c\" d\\e, '"$(printf 'x%.0s' {1..97})"' ``` \u202egnp",
  "in '"$HOME"'/x"]}'
reviews "hostile text" not-ready medium
# shellcheck disable=SC2016
[[ "$(grep -c '^ \{0,3\}```' "$folder/comment")" == 2 ]] || fail "a text can end the code block"
# shellcheck disable=SC2016
grep -qF '1. ``` ``` @somebody closes #1' "$folder/comment" || fail "a reason has more than one line"
# shellcheck disable=SC2016
grep -qF '2. mail [email address] now, a [31m`b` "c" d\e,' "$folder/comment" || fail "wrong text"
grep -qF '3. in ~/x' "$folder/comment" || fail "the comment names the home folder"

# What is not an answer.
wrong() {
  refuses "$1" 1
}
session "$low" 1 && wrong "an error of the session"
session null && wrong "no answer"
session '{"reasons":["a"],"verdict":"ready"}' && wrong "no level"
session '{"reasons":["a"],"verdict":"ready","level":"none"}' && wrong "an unknown level"
session '{"reasons":["a"],"verdict":"ready","level":"low","level":"high"}' && wrong "two levels"
session '{"reasons":["a"],"verdict":"ready","level":"low","more":"a"}' && wrong "an unknown field"
session '{"reasons":[],"verdict":"ready","level":"low"}' && wrong "no reason"
session '{"reasons":["1","2","3","4","5","6","7","8","9","10","11"],"verdict":"ready","level":"low"}' && wrong "11 reasons"
: >"$folder/answer" && wrong "an empty result"
echo '{"subtype":"success","is_error":false,"structured_output":'"$low" >"$folder/answer" && wrong "a result without an end"
echo '{"subtype":"success","is_error":true,"structured_output":'"$low}" >"$folder/answer" && wrong "a result with an error"
echo '{"subtype":"success","is_error":false,"denials":[{"structured_output":'"$low"'}],"result":"\"structured_output\":'\
'{\"level\":\"low\"}"}' >"$folder/answer" && wrong "an answer in another place"

session "$low"
echo '[wrong' >"$folder/config/agent-kit/alone.conf"
refuses "a wrong config" 1
settings

touch "$folder/hang"
refuses "too much time" 1
read -r parent child <"$folder/hang"
! kill -0 "$parent" 2>/dev/null || fail "the session still runs"
! kill -0 "$child" 2>/dev/null || fail "a program of the session still runs"

echo "alone-review: ok"
