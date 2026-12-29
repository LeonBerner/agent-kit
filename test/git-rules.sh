#!/usr/bin/env bash
# Runs on any machine with git, as the current user. It uses temporary repos and a fake gh.
set -euo pipefail

hook="$(cd "$(dirname "$0")/.." && pwd)/hooks/git-rules.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
unset KIT_ANY_TITLE KIT_ALLOW_DEFAULT_BRANCH KIT_ALLOW_ARTIFACT_LINKS KIT_ALLOW_SESSION_LINKS KIT_ALLOW_MERGE
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
failures=0

# Usage: expect <exit code> <branch|title|link> <command as JSON text>
expect() {
  local code=0
  printf '{"tool_input":{"command":"%s","description":"Test"}}' "$3" | sh "$hook" "$2" 2>/dev/null || code=$?
  if [[ "$code" != "$1" ]]; then
    echo "git-rules: expected $1, got $code from $2: $3" >&2
    failures=$((failures + 1))
  fi
}

# Usage: asks <what the question names, or "" for no question> <command as JSON text>
asks() {
  local output expected="" code=0
  [[ -z "$1" ]] || expected='{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask",'\
'"permissionDecisionReason":"Claude wants to merge '"$1"'. Only the user can allow this, so do not work around the question."}}'
  output="$(printf '{"tool_input":{"command":"%s","description":"Test"}}' "$2" | sh "$hook" merge 2>&1)" || code=$?
  if [[ "$code" != 0 || "$output" != "$expected" ]]; then
    echo "git-rules: expected a question about '$1', got $code and '$output' from: $2" >&2
    failures=$((failures + 1))
  fi
}

# Usage: titled <exit code> <title>
titled() {
  git commit -q --allow-empty -m "$2"
  expect "$1" title "git commit -m x"
}

git init -q -b main "$work/repo"
cd "$work/repo"
expect 0 branch "git commit -m x"
git commit -q --allow-empty -m "feat: first"

expect 2 branch "git commit -m x"
expect 2 branch "git add -A && git commit --amend --no-edit"
expect 2 branch "git add -A\ngit commit -F - <<'E'\nfeat: a\nE"
expect 2 branch "git commit -m \\\"feat: a\\\" && git push"
expect 0 branch "git switch -c work && git commit -m x"
expect 0 branch "git checkout -b work\ngit commit -m x"
expect 0 branch "git log --grep commit"
expect 0 branch "echo git commit"
expect 0 branch "cat > notes <<'E'\ngit commit -m x\nE"
KIT_ALLOW_DEFAULT_BRANCH=1 expect 0 branch "git commit -m x"
cd "$work"
expect 2 branch "cd $work/repo && git commit -m x"
expect 2 branch "git -C $work/repo commit -m x"
expect 0 branch "git -C $work/missing commit -m x"
expect 2 branch "cd \\\"$work/repo\\\" && git commit -m x"
expect 2 branch "git -C \\\"$work/repo\\\" commit -m x"
expect 2 branch "cd $work && cd repo && git commit -m x"
expect 0 branch "(cd $work/repo && git status); git commit -m x"
expect 0 branch "cd \\\"\$REPO\\\" && git commit -m x"
expect 2 branch "cd \\\"\$OTHER\\\" && git status; cd $work/repo && git commit -m x"
expect 0 branch "R=$work/repo; git -C \\\"\$R\\\" switch -c x; cd $work/repo && git commit -m x"

# A space in the folder, in each way to write it.
git init -q -b main "$work/my repo"
git -C "$work/my repo" commit -q --allow-empty -m "Add a thing"
for folder in "\\\"$work/my repo\\\"" "'$work/my repo'" "$work/my\\\\ repo" "$work/\\\"my repo\\\"" "'my repo'"; do
  expect 2 branch "cd $folder && git commit -m x"
  expect 2 branch "git -C $folder commit -m x"
  expect 2 title "cd $folder && git commit -m x"
  expect 2 title "git -C $folder commit -m x"
done
git -C "$work/my repo" commit -q --allow-empty -m "docs: add https://claude.ai/""artifact/Abc123"
expect 2 link "cd \\\"$work/my repo\\\" && git commit -m x"
expect 2 link "git -C '$work/my repo' commit -m x"
cd repo
expect 0 branch "cd $work && rm -rf repo && mkdir repo && cd repo && git init && git commit -m x"
# The shell is on the default branch, and the commit is in a worktree that only the shell can find.
expect 0 branch "T=$work; git add -A; cd \$T/wt-plan && git commit -m \\\"x\\\""
expect 0 branch "T=$work; git add -A; git -C \\\"\$T/wt\\\" commit -m x"
expect 0 branch "git add -A; cd \\\"\$(git rev-parse --show-toplevel)/../wt\\\" && git commit -m x"
expect 0 branch "git add -A; git -C \`cat folder\` commit -m x"
expect 2 branch "git -C '../my repo' status && git commit -m x"
expect 2 branch "git commit -m \\\"\$(cat <<'E'\nfix: say \\\"it's\\\"\nE\n)\\\""
expect 0 branch "printf 'first; git commit -m x; then push'"

git switch -q -c work
git switch -q -c other
echo a >file
git add file
git commit -q -m "feat: add a file"
# From another branch, a switch to the default branch and then a commit.
for switch in "git checkout main" "git switch main" "git checkout -q main 2>/dev/null" \
  "cd $work/repo; git checkout main" "git switch main || git checkout -b main" "git switch work && git switch main"; do
  expect 2 branch "$switch && git commit -m x"
  expect 2 branch "$switch\ngit pull\ngit commit -m x"
done
expect 0 branch "git checkout main -- file && git commit -m x"
expect 0 branch "git checkout main file && git commit -m x"
expect 0 branch "git checkout -p main && git commit -m x"
expect 0 branch "git switch main && git pull && git switch -c x && git commit -m x"
expect 0 branch "git switch main && git pull && git checkout -b x && git commit -m x"
expect 0 branch "git switch main && git pull && git switch work && git commit -m x"
expect 0 branch "git switch main && git pull && git checkout work && git commit -m x"
expect 0 branch "gh pr create --title 'fix: a' --body 'Run:\ngit checkout main\ngit commit -m x'"
expect 0 branch "git switch main && git pull && git switch - && git commit -m x"
expect 0 branch "git switch main && git pull && git switch -c \\\"\$NAME\\\" && git commit -m x"
expect 0 branch "git switch main && git co -b x && git commit -m x"
expect 0 branch "git switch main && gh pr checkout 5 && git commit -m x"
expect 0 branch "git checkout --detach main && git commit -m x"
expect 0 branch "if false; then git switch main; fi; git commit -m x"
expect 0 branch "git switch main\nif true; then git switch x; else git switch -c x; fi\ngit commit -m x"
mkdir docs
git branch docs
expect 0 branch "git switch main && git pull && git switch docs && git commit -m x"
rmdir docs
expect 0 branch "git commit -m x && git switch main"
expect 0 branch "git -C '../my repo' switch main && git commit -m x"
git switch -q main
expect 2 branch "git commit -m x && git switch -c x"
expect 2 branch "git switch -c x && git switch main && git commit -m x"
# A quote in a comment, and a "#" in quotes.
expect 0 branch "# Let's branch first\ngit switch -c x\n# Don't add all\ngit add a\ngit commit -m \\\"feat: a\\\""
expect 0 branch "# Don't use main\ngit switch -c x\ngit add 'a b.ts'\ngit commit -m \\\"feat: a\\\""
expect 0 branch "git status # Don't\n\n  # it's\ngit switch -c x # it's\ngit add 'a b.ts'\ngit commit -m x"
expect 0 branch "git switch -c x; git commit -m \\\"feat: a\n\n# Don't\\\"; git add 'b c'; git commit -m y"
expect 2 branch "git add 'a#b' && git commit -m \\\"feat: a\n# it's\\\" && git push"
expect 2 branch "echo \\\"a\n# b\\\" 'c'; git commit -m x"
expect 0 branch "git switch work && git commit -m x"
expect 0 branch "git fetch && git checkout new && git commit -m x"
git merge -q other
expect 2 branch "git checkout file && git commit -m x"
git reset -q --hard HEAD~1

git switch -q work
expect 0 branch "git commit -m x"
titled 0 "feat(auth)!: reject a token"
titled 0 "docs: explain"
titled 0 "fixup! Add a thing"
titled 2 "Add a thing"
titled 2 "update: things"
titled 2 "feat add"
message="$(printf '{"tool_input":{"command":"git commit -m x"}}' | sh "$hook" title 2>&1 || true)"
for part in "'feat add' is not a Conventional Commit" "the repo documents" "do not rewrite it" "KIT_ANY_TITLE=1"; do
  if [[ "$message" != *"$part"* ]]; then
    echo "git-rules: the message for a wrong title must say: $part" >&2
    failures=$((failures + 1))
  fi
done
if [[ "$message" == *"ask them"* || "$message" == *"work around"* ]]; then
  echo "git-rules: the message for a wrong title must not make Claude stop and ask" >&2
  failures=$((failures + 1))
fi
expect 0 title "git status"
KIT_ANY_TITLE=1 expect 0 title "git commit -m x"
GIT_COMMITTER_DATE="2020-01-01T00:00:00Z" git commit -q --allow-empty -m "An old title"
expect 0 title "git commit -m x"

link="https://claude.ai/""artifact/Abc123"
echo "See $link" >notes.md
git add notes.md
git commit -q -m "docs: add notes"
expect 2 link "git add -A && git commit -m x"
expect 0 link "git status"
KIT_ALLOW_ARTIFACT_LINKS=1 expect 0 link "git commit -m x"
KIT_ALLOW_SESSION_LINKS=1 expect 2 link "git commit -m x"
echo "See the branch prototype/notes" >notes.md
git commit -q -a -m "docs: remove the link"
expect 0 link "git commit -m x"
git commit -q --allow-empty -m "docs: add more" -m "From $link"
expect 2 link "git commit -m x"
git commit -q --allow-empty -m "docs: explain claude.ai artifacts"
expect 0 link "git commit -m x"

session="https://claude.ai/code/""session_Example"
codex="https://chatgpt.com/codex/tasks/""task_Example"
for url in "$session" "$codex"; do
  git commit -q --allow-empty -m "docs: add more" -m "Claude-Session: $url"
  expect 2 link "git commit -m x"
  KIT_ALLOW_SESSION_LINKS=1 expect 0 link "git commit -m x"
  KIT_ALLOW_ARTIFACT_LINKS=1 expect 2 link "git commit -m x"
done
GIT_COMMITTER_DATE="2020-01-01T00:00:00Z" git commit -q --allow-empty -m "docs: an old commit" -m "$session"
expect 0 link "git commit -m x"
allowed="Generated with [Claude Code](https://claude.com/claude-code)
See https://claude.ai/code, https://claude.ai/code/routines and https://code.claude.com/docs/en/sessions
Co-Authored-By: Claude <noreply@anthropic.com>"
git commit -q --allow-empty -m "docs: add more" -m "$allowed"
expect 0 link "git commit -m x"

mkdir "$work/bin"
printf '#!/bin/sh\ncase "$*" in "pr view 52 "*) echo "${FAKE_52:-}" ;; *body*) echo "${FAKE_BODY:-}" ;; *) echo "${FAKE_TITLE:-}" ;; esac\n' >"$work/bin/gh"
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"
FAKE_TITLE="Add a thing" expect 2 title "gh pr create --title x"
FAKE_TITLE="feat: add a thing" expect 0 title "gh pr create --title x"
FAKE_TITLE="" expect 0 title "gh pr create --title x"

for command in "gh pr create --title x" "git push && gh pr edit --body-file body.md"; do
  FAKE_BODY="Adds a thing. $session" expect 2 link "$command"
  FAKE_BODY="Adds a thing. $session" KIT_ALLOW_SESSION_LINKS=1 expect 0 link "$command"
  FAKE_BODY="$allowed" expect 0 link "$command"
  FAKE_BODY="" expect 0 link "$command"
done
FAKE_BODY="$session" expect 0 link "gh pr view"
# The pull request of the start folder or of the present branch is not the one of the command.
FAKE_BODY="$session" expect 0 link "cd \\\"\$WT\\\" && gh pr create --title x"
FAKE_TITLE="Add a thing" expect 0 title "cd \\\"\$WT\\\" && gh pr create --title x"
FAKE_BODY="$session" expect 0 link "gh pr edit 52 --title x"
FAKE_TITLE="Add a thing" expect 0 title "gh pr edit 52 --title x"
FAKE_52="$session" expect 2 link "gh pr edit 52 --title x"
FAKE_52="Add a thing" expect 2 title "gh pr edit 52 --title x"
FAKE_BODY="$session" expect 2 link "gh pr edit --title x"
message="$(printf '{"tool_input":{"command":"gh pr edit 52 --title x"}}' | FAKE_52="$session" sh "$hook" link 2>&1 || true)"
if [[ "$message" != *"gh pr edit 52 --body-file"* ]]; then
  echo "git-rules: the message for a link in a pull request must name the pull request" >&2
  failures=$((failures + 1))
fi
# An issue or a comment: only the text of the command counts.
for command in "gh issue create --title x --body" "gh issue comment 1 --body" "gh issue edit 1 --body" \
  "gh issue close 1 --comment" "gh pr comment 1 --body" "gh pr review 1 --comment --body"; do
  expect 2 link "$command 'Done. $session'"
  expect 2 link "$command \\\"\$(cat <<'E'\nDone.\n\n$session\nE\n)\\\""
  KIT_ALLOW_SESSION_LINKS=1 expect 0 link "$command 'Done. $session'"
  expect 0 link "$command 'See https://claude.ai/code'"
  expect 0 title "$command 'Done. $session'"
done
expect 0 link "gh issue list --search '$session'"
expect 0 link "echo '$session'; gh issue view 1"

git update-ref refs/remotes/origin/work HEAD
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/work
expect 2 branch "git commit -m x"
git switch -q main
expect 0 branch "git commit -m x"

for merge in "gh pr merge 1" "cd $work && gh pr merge --auto --squash 1" "gh pr merge 1 --squash | tail -1" \
  "git push\ngh pr merge -R owner/repo 1" "gh pr merge 1 --repo=owner/repo" "gh -R owner/repo pr merge 1" \
  "gh pr --repo owner/repo merge 1" "gh pr merge --subject 'fix: a' \\\\\n  1" "KIT_ALLOW_MERGE=1 gh pr merge 1" \
  "gh pr merge \\\"1\\\" --body \\\"say \\\\\\\"hi\\\\\\\" \\\\\\\\ é\\\"" "if true; then gh pr merge 1; fi" \
  "if gh pr merge 1; then echo ok; fi" "until gh pr merge 1; do sleep 30; done" \
  "fj pr merge 1" "tea pulls merge 1" "tea pull m 1" "tea pr merge --style squash 1"; do
  asks "a pull request (1)" "$merge"
done
asks "a merge request (5)" "glab mr merge 5 --yes"
asks "a merge request (5)" "glab -R group/repo mr accept 5"
asks "a stack of pull requests (7)" "gh stack merge 7"
asks "a stack of pull requests" "gs merge"
asks "a pull request (feat/x)" "gh pr merge feat/x --squash"
asks "a pull request (https://github.com/o/r/pull/1)" "gh pr merge --squash 'https://github.com/o/r/pull/1'"
asks "a pull request (1), a stack of pull requests (2)" "gh pr merge 1 && gh stack merge 2"
for merge in "gh pr merge" "gh pr merge --body" "for n in 1 2; do gh pr merge \$n; done" "gh pr merge 'a\\\"b\\\\c'"; do
  asks "a pull request" "$merge"
done
for other in "gh pr view 1" "gh pr view merge" "gh pr -R" "gh pr list --search 'pr merge'" "gh stack view" \
  "gh pr merge --help" "gh pr merge 1 -h" "glab mr merge --help" "gh stack merge --help" \
  "gh stack submit" "glab mr view 5" "glab mr create --title merge" "tea pr list" "git merge work" "ls" \
  "echo \\\"gh pr merge 1\\\"" "git commit -m 'docs: run it; gh pr merge 1; done'" "git status # gh pr merge 1" \
  "gh pr create --title x --body-file - <<'E'\ngh pr merge 1\nE"; do
  asks "" "$other"
done
KIT_ALLOW_MERGE=1 asks "" "gh pr merge 1"
KIT_ALLOW_MERGE=1 asks "" "glab mr merge 5"

# A push. The remote "deploy" is no host of pull requests.
git init -q --bare "$work/remote.git"
git init -q --bare "$work/upstream.git"
git init -q --bare "$work/deploy.git"
git init -q -b main "$work/push"
cd "$work/push"
git remote add origin "$work/remote.git"
git remote add upstream "$work/upstream.git"
git remote add deploy "$work/deploy.git"
expect 0 branch "git commit -m x && git push -u origin main"
git commit -q --allow-empty -m "feat: first"
expect 0 branch "git push -u origin main"
expect 0 branch "git push"
expect 0 branch "git push upstream main"
git push -q -u origin main 2>/dev/null
git push -q upstream main 2>/dev/null
git push -q deploy main 2>/dev/null
git tag v1

# Each of these changes the default branch, whichever branch is checked out.
changes_default=("git push origin main" "git push origin HEAD:main" "git push origin :main" "git push origin +main"
  "git push origin feat/a:refs/heads/main" "git push origin \\\"HEAD:main\\\"" "git push origin +HEAD:refs/heads/main"
  "git push --delete origin main" "git push origin feat/a main" "git push origin main --tags" "git push --all"
  "git push origin --branches" "git push --mirror origin" "git push -o ci.skip origin main"
  "git push --push-option ci.skip origin main" "git push --recurse-submodules check origin main"
  "git push --force-with-lease origin main" "git push origin main 2>&1 | tail -3" "git push origin tag v1 main"
  "git status\ngit push origin main" "GIT_TRACE=1 git push origin main" "git push origin \$SHA:main"
  "git push upstream main" "git push --all upstream")
# These push the present branch.
pushes_present=("git push" "git push origin" "git push -u origin HEAD" "git push origin @" "git push origin +HEAD"
  "git push --follow-tags" "git push --force" "git push -o ci.skip" "git push --push-option ci.skip origin"
  "git push \\\\\n  -u origin HEAD" "git push --repo origin" "git push --repo=origin"
  "git push 2>&1 | tail -3" "git fetch && git push"
  "git push upstream HEAD" "git push -o" "git push --repo" "git push origin --push-option")
# These leave the default branch alone, whichever branch is checked out.
leaves_default=("git push origin feat/a" "git push -u origin feat/main-menu" "git push origin maintenance"
  "git push origin main:feat/a" "git push origin main:refs/heads/feat/main" "git push origin :feat/a"
  "git push --delete origin feat/a" "git push --tags" "git push origin --tags" "git push origin v1"
  "git push origin tag v1" "git push origin tag main" "git push origin HEAD:refs/for/main"
  "git push origin tag" "git push --help" "git push -h" "git push --dry-run origin main"
  "git push deploy main" "git push deploy" "git push --all deploy" "git push -u deploy HEAD" "git push --repo deploy"
  "git push -o main origin feat/a" "git push --push-option main origin feat/a" "git push --repo deploy --all"
  "git push origin \\\"\$BRANCH\\\"" "git push origin \$BRANCH" "git push origin HEAD:\$BRANCH" "git stash push"
  "git stash push -m main" "echo git push origin main" "echo 'run it; git push origin main'" "git status # git push"
  "git log --grep push" "git tag -m 'docs: explain\n\ngit push origin main' v2"
  "gh pr create --title x --body 'Run:\ngit push origin main'" "cat > notes <<'E'\ngit push origin main\nE")

for push in "${changes_default[@]}" "${pushes_present[@]}"; do
  expect 2 branch "$push"
  expect 0 title "$push"
  expect 0 link "$push"
done
for push in "${leaves_default[@]}"; do expect 0 branch "$push"; done
KIT_ALLOW_DEFAULT_BRANCH=1 expect 0 branch "git push"
KIT_ALLOW_DEFAULT_BRANCH=1 expect 0 branch "git push origin HEAD:main"
expect 0 branch "git switch -c feat/a && git push -u origin HEAD"
expect 0 branch "git checkout -b feat/a\ngit push"
expect 2 branch "git switch -c feat/a && git push origin HEAD:main"
expect 0 branch "git switch \\\"\$NAME\\\" && git push"
expect 2 branch "git switch \\\"\$NAME\\\" && git push origin main"
expect 0 branch "gh pr checkout 5 && git push"
expect 0 branch "gh pr create --title x"
expect 0 branch "git push -u origin feat/a && gh pr create --base main --title x"
expect 0 branch "cd \\\"\$DIR\\\" && git push"
expect 0 branch "git -C $work/missing push origin main"
git config branch.main.pushRemote deploy
expect 0 branch "git push"
expect 2 branch "git push origin"
git config branch.main.pushRemote upstream
expect 2 branch "git push"
git config --unset branch.main.pushRemote
message="$(printf '{"tool_input":{"command":"git push"}}' | sh "$hook" branch 2>&1 || true)"
for part in "'main', the default branch" "git switch -c <name>" "Push that branch" "open a pull request"; do
  if [[ "$message" != *"$part"* ]]; then
    echo "git-rules: the message for a push must say: $part" >&2
    failures=$((failures + 1))
  fi
done

git switch -q -c feat/a
for push in "${changes_default[@]}"; do expect 2 branch "$push"; done
for push in "${pushes_present[@]}" "${leaves_default[@]}"; do expect 0 branch "$push"; done
expect 2 branch "git switch main && git merge feat/a && git push"
expect 2 branch "git checkout main && git pull && git merge --no-ff feat/a && git push origin HEAD"
expect 0 branch "git switch main && git pull && git switch feat/a && git push"
expect 0 branch "git switch main && git push origin feat/a"
git switch -q --detach
expect 0 branch "git push origin HEAD"
expect 0 branch "git push origin HEAD:feat/a"
expect 2 branch "git push origin HEAD:main"
expect 2 branch "git push --all"
cd "$work"
expect 2 branch "git -C push push origin main"
expect 2 branch "cd push && git push origin main"
expect 2 branch "(cd push && git push origin main)"
expect 0 branch "(cd push && git status); git push origin main"
# A folder of another repo has another branch.
expect 0 branch "cd push && git switch main && cd ../repo && git push"
cd push
# Without "main" or "master" as the name of the default branch.
git push -q origin HEAD:refs/heads/trunk 2>/dev/null
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
expect 2 branch "git push origin HEAD:trunk"
expect 2 branch "git push --all"
expect 0 branch "git push origin main"
expect 0 branch "git switch main && git push"
# After the command, only the commit counts.
git commit -q --allow-empty -m "Add a thing"
expect 2 title "git commit -m x && git push origin HEAD:trunk"
expect 0 title "git push origin HEAD:trunk"

[[ "$failures" == 0 ]] || exit 1
echo "git-rules: ok"
