#!/bin/sh
# Reviews one pull request on GitHub in a session of its own, and writes the result in a comment. It never merges and
# never approves. It runs on macOS and Linux, and needs git, gh and claude.
#
#   review.sh <owner/name> <number>
#
# It prints "<commit> TAB <ready|not-ready|cannot-judge> TAB <low|medium|high>". A second run for the same commit changes
# the comment of the first one.
#
# Everything in the pull request is from somebody else. So the session has only tools that read, in a folder with
# nothing but files that this script wrote, and no code, hook or setting of the change runs. The script takes the level
# of the session, and raises it if a path in the file risky-paths changed, or if the session could not see or judge the
# full change.
#
# Exit codes: 0 the comment is written. 1 an error, or more than 30 minutes, and then there is no verdict. 2 wrong
# arguments. stdout has text only with code 0.
set -eu

export LC_ALL=C
umask 077
unset CDPATH

say() {
  printf 'review.sh: %s\n' "$*" >&2
}

die() {
  say "$1"
  exit 1
}

usage() {
  say "$1. Usage: review.sh <owner/name> <number>"
  exit 2
}

# git without the settings of the user, who could have a filter or a hook that runs for the files of the change.
clean_git() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
    -u GIT_COMMON_DIR -u GIT_NAMESPACE -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS -u GIT_EXTERNAL_DIFF \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ATTR_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 \
    git "$@"
}

# Usage: read_pull. Sets name, head, base, issues, left_out and foreign, and writes given/pull-request.md.
read_pull() {
  # A pull request can also name an issue of another repo, maybe a private one. Its text must not get into the comment.
  # shellcheck disable=SC2016
  gh api graphql -f owner="${repo%/*}" -f name="${repo#*/}" -F number="$number" -f query='
    query($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) {
        nameWithOwner
        pullRequest(number: $number) {
          title body headRefOid
          baseRef { target { oid } }
          closingIssuesReferences(first: 100) { nodes { number repository { nameWithOwner } } }
        }
      }
    }' --jq '
    .data.repository | .nameWithOwner as $repo | .pullRequest as $pull
    | ($pull.closingIssuesReferences.nodes | map(select(.repository.nameWithOwner == $repo) | .number)) as $closes
    | [$pull.body | scan("(?i)\\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?|refs?):?\\s+#([1-9][0-9]{0,8})\\b") | .[0]
        | tonumber] as $named
    | (reduce ($closes + $named)[] as $new ([]; if any(.[]; . == $new) then . else . + [$new] end)) as $all
    | ([$repo, $pull.headRefOid, $pull.baseRef.target.oid // "none",
        ($pull.closingIssuesReferences.nodes | length) - ($closes | length),
        ($all[:5] | join(" ")), ($all[5:] | join(" "))] | @tsv), "# " + $pull.title, "", $pull.body' \
    >"$tmp/pull" </dev/null || die "GitHub gives no pull request $number of $repo"
  IFS="$tab" read -r name head base foreign issues left_out <"$tmp/pull"
  sed 1d "$tmp/pull" >"$tmp/given/pull-request.md"
  case "$head$base" in
    '' | *[!0-9a-f]*) die "GitHub does not say which commits the pull request has. Does its base branch still exist?" ;;
  esac
}

# Usage: counts <kit|user:login|other>. Says if this author can write to the repo, or is the account of the kit.
counts() {
  case "$1" in
    kit) return 0 ;;
    user:*)
      can=0
      can_write "${1#user:}" || can=$?
      [ "$can" -ne 2 ] || die "GitHub does not say if the author of an issue or a comment can write to the repo"
      return "$can"
      ;;
    *) return 1 ;;
  esac
}

# Each line of a text of somebody gets a ">" at its start, so no text can look like a line of this script.
# shellcheck disable=SC2016
quote='
  def quoted($most): gsub("\r\n?"; "\n") | length as $all | (.[:$most] | split("\n")[] | "> " + .),
    if $all > $most then "(This text is cut off here. \($all - $most) more characters are not here.)" else empty end;
  def user: if .author.__typename? == "User" and (.author.login | test("^[A-Za-z0-9_-]+$")) then "user:" + .author.login
    else "other" end;'

# Adds an issue to given/issue.md, with the questions of the kit and the answers. Adds its epic to $epics.
# Usage: read_issue <number> <title of the part>
read_issue() {
  # shellcheck disable=SC2016
  if ! gh api graphql -f owner="${name%/*}" -f name="${name#*/}" -F number="$1" -f query='
    query Issue($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) {
        nameWithOwner
        issueOrPullRequest(number: $number) { ... on Issue {
          title body viewerDidAuthor author { login __typename } repository { nameWithOwner }
          parent { number repository { nameWithOwner } }
        } }
      }
    }' --jq "$quote"'
    .data.repository | .nameWithOwner as $repo | .issueOrPullRequest | select(.repository.nameWithOwner == $repo)
    | (if .viewerDidAuthor == true then "kit" else user end) + " "
      + (if .parent == null then "-" elif .parent.repository.nameWithOwner == $repo then "\(.parent.number)" else "other" end),
      (.title | quoted(1000)), ">", (.body // "" | quoted(30000))' \
    >"$tmp/issue" 2>"$tmp/error" </dev/null; then
    # The text of the pull request can name an issue that does not exist.
    grep -q 'Could not resolve to an issue or pull request' "$tmp/error" || die "GitHub does not give issue $1"
    # On an error, gh prints the answer of GitHub without the filter.
    : >"$tmp/issue"
  fi
  if [ ! -s "$tmp/issue" ]; then
    printf '#%s is not an issue of this repo, so it is not here.\n\n' "$1"
    return
  fi
  read -r author parent <"$tmp/issue"
  printf '# %s\n\n' "$2"
  if counts "$author"; then
    if [ "$author" = kit ]; then echo "The account of the kit wrote this:"; else echo "A person who can write to this repo wrote this:"; fi
    sed 1d "$tmp/issue"
  else
    echo "Its author cannot write to this repo, so its text is not here."
  fi
  echo
  case "$2" in
    Epic*) ;;
    *)
      case "$parent" in
        -) ;;
        other) printf 'The epic of issue %s is in another repo, so its text is not here.\n\n' "$1" ;;
        *) case " $issues $epics " in *" $parent "*) ;; *) epics="$epics $parent" ;; esac ;;
      esac
      ;;
  esac
  read_answers "$1"
}

# Prints the questions of the kit on an issue, and each later comment that can be an answer. shared/tracker.md and
# alone.md say which ones can: a person who can write is the author, and it does not have the mark of the kit. One of the
# present account counts only if that is the owner's own.
# Usage: read_answers <number>
read_answers() {
  # shellcheck disable=SC2016
  gh api graphql --paginate -f owner="${name%/*}" -f name="${name#*/}" -F number="$1" -f query='
    query Answers($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
      repository(owner: $owner, name: $name) {
        issue(number: $number) {
          comments(first: 100, after: $endCursor) {
            nodes { viewerDidAuthor body author { login __typename } }
            pageInfo { hasNextPage endCursor }
          }
        }
      }
    }' --jq "$quote def own_account: $own_account;"'
    .data.repository.issue.comments.nodes[]
    | (if .body | test("^\\s*<!-- agent-kit") then
        if .viewerDidAuthor == true and (.body |
          test("^<!-- agent-kit -->\r?\n(.*\n)*\\*\\*(Question [0-9]+:|For you to do:|The run has a question)"))
        then "question" else "other" end
      elif .viewerDidAuthor == true and (own_account | not) then "other"
      else user end) as $who
    | select($who != "other") | "@ " + $who, (.body | quoted(5000))' \
    >"$tmp/comments" </dev/null || die "GitHub does not list the comments of issue $1"

  awk '$1 == "@" && $2 == "question" { asked = 1 } $1 == "@" && asked && sub(/^user:/, "", $2) { print $2 }' \
    "$tmp/comments" | sort -u >"$tmp/people"
  echo question >"$tmp/allowed"
  while read -r person <&3; do
    ! counts "user:$person" || echo "user:$person" >>"$tmp/allowed"
  done 3<"$tmp/people"
  awk -v title="## The questions of the kit on issue $1 and the answers, the oldest first" -v most=20 '
    NR == FNR { allowed[$1] = 1; next }
    $1 == "@" {
      if ($2 == "question") asked = 1
      on = asked && ($2 in allowed)
      if (on) part[++count] = $2 == "question" ? "The kit asked:" : "A person who can write to this repo wrote after a question:"
      next
    }
    on { part[count] = part[count] "\n" $0 }
    END {
      if (!count) exit
      print title "\n"
      first = count > most ? count - most + 1 : 1
      if (first > 1) print "(" first - 1 " older comments are not here.)\n"
      for (i = first; i <= count; i++) print part[i] "\n"
    }' "$tmp/allowed" "$tmp/comments"
}

# Usage: read_issues. Writes given/issue.md.
read_issues() {
  own_account="$(awk -F '\t' '$1 == "machine.account" { print ($2 == "own" ? "true" : "false") }' "$tmp/config")"
  epics=""
  {
    for issue in $issues; do read_issue "$issue" "Issue $issue"; done
    for issue in $epics; do read_issue "$issue" "Epic $issue, which an issue above belongs to"; done
    [ -n "$issues" ] || echo "The pull request names no issue of this repo."
    [ -z "$left_out" ] || echo "The pull request also names these issues, and their text is not here: $left_out"
    [ "$foreign" -eq 0 ] || echo "It also closes issues of other repos. Their text is not here."
  } >"$tmp/given/issue.md"
}

# Usage: export_tree <commit> <folder>
export_tree() {
  mkdir "$2"
  # git refuses a path with "..", and core.symlinks makes a symlink a file that holds its target.
  rm -f "$tmp/git/index"
  if ! in_copy read-tree "$1" || ! in_copy -c core.symlinks=false --work-tree="$2" checkout-index --all; then
    die "git cannot write the files of $1. On this machine, two names can differ only in upper and lower case"
  fi
  # Claude Code could take the first two as its own settings. The others hide files from the Grep tool, also outside of a
  # git repo, where it ignores .gitignore.
  find "$2" \( -iname .claude -o -iname .mcp.json -o -iname .ignore -o -iname .rgignore \) -prune -exec rm -rf {} +
}

in_copy() {
  clean_git --git-dir="$tmp/git" "$@"
}

# Usage: read_change. Writes the code, the diff and the list of changed paths.
read_change() {
  # The commit of the base in the pull request can be old, so this takes the point where the branch left the base now.
  start="$(gh api "repos/$name/compare/$base...$head" --jq .merge_base_commit.sha </dev/null)" ||
    die "GitHub does not say where the branch starts"
  case "$start" in '' | *[!0-9a-f]*) die "GitHub does not say where the branch starts" ;; esac

  # git cannot fetch from a repo with the other format, and only a commit ID of SHA-256 has 64 digits.
  if [ "${#head}" -eq 64 ]; then format=sha256; else format=sha1; fi
  clean_git init --quiet --bare --template= --object-format="$format" "$tmp/git"
  # A .gitattributes of the change could hide a file from the diff, or change what git writes.
  mkdir "$tmp/git/info"
  echo '* !diff !text !eol !crlf !ident !filter !working-tree-encoding' >"$tmp/git/info/attributes"
  in_copy -c credential.helper='!gh auth git-credential' -c gc.auto=0 -c maintenance.auto=false \
    -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60 \
    fetch --quiet --depth=1 --no-tags "https://github.com/$name.git" "$start" "$head" </dev/null ||
    die "git cannot fetch the commits"

  export_tree "$start" "$tmp/given/base"
  export_tree "$head" "$tmp/given/code"
  in_copy diff --no-ext-diff --no-textconv --no-color -M "$start" "$head" -- >"$tmp/given/change.diff"
  # Without a search for renamed files, both the old and the new path are in the list. Each path has a line of its own,
  # and a new line in a path becomes another character.
  in_copy diff-tree -r -z --raw --no-renames "$start" "$head" -- >"$tmp/raw"
  tr '\000\n' '\n\001' <"$tmp/raw" >"$tmp/changes"
  sed -n 'n;p' "$tmp/changes" >"$tmp/changed"
  [ "$(tr -dc '\000' <"$tmp/raw" | wc -c)" -eq $(($(wc -l <"$tmp/changed") * 2)) ] ||
    die "the list of changed paths is not complete"
}

# Usage: find_risky. Writes the changed paths that raise the level to the file risky, one in each line.
find_risky() {
  clean_git init --quiet --template= "$tmp/empty"
  {
    cat "$kit/skills/alone/risky-paths" || die "the file risky-paths is missing"
    awk -F '\t' '$1 == "always-ask.path" { print $2 }' "$tmp/config"
  } >"$tmp/patterns"
  # Without "./", git reads a name such as ":(top)x" as an option.
  sed 's|^|./|' "$tmp/changed" | tr '\n' '\000' >"$tmp/names"
  code=0
  # macOS and make find a file also if upper and lower case differ.
  clean_git -C "$tmp/empty" -c core.excludesFile="$tmp/patterns" -c core.ignoreCase=true \
    check-ignore --no-index -z --stdin <"$tmp/names" >"$tmp/found" || code=$?
  [ "$code" -le 1 ] || die "git cannot compare the changed paths with the patterns"
  {
    tr '\000' '\n' <"$tmp/found" | sed 's|^\./||'
    # A submodule is code of another repo, and only its commit is in the diff.
    awk 'NR % 2 { submodule = /^:160000 / || /^:[0-7]+ 160000 /; next } submodule' "$tmp/changes"
  } | sort -u >"$tmp/risky"
}

# Usage: find_unseen. Writes each reason why the session gets less than the full change to the file unseen.
# Tried with Claude Code 2.1.352: Grep leaves out a line of more than 500 characters, and stops at a NUL. Read shows at
# most 50,000 tokens at once, and a token has at least one byte.
find_unseen() {
  in_copy diff --numstat -z --no-ext-diff --no-textconv --no-renames "$start" "$head" -- >"$tmp/lines"
  {
    tr '\000\n' '\n\001' <"$tmp/lines" | sed -n "s/^-$tab-$tab\(.*\)/Binary for git, so the diff does not show it: \1/p"
    [ "$(tr -dc '\000' <"$tmp/given/change.diff" | wc -c)" -eq 0 ] || echo "The diff has a NUL character."
    iconv -f UTF-8 -t UTF-8 <"$tmp/given/change.diff" >/dev/null 2>&1 || echo "The diff has text that is not UTF-8."
    [ "$(wc -c <"$tmp/given/change.diff")" -le 50000 ] || echo "The diff has more than 50,000 bytes."
    # In UTF-8, each of these bytes continues a character.
    awk '/^[-+]/ { gsub(/[\200-\277]/, ""); if (length($0) > 500) found = 1 } END { exit found }' \
      "$tmp/given/change.diff" || echo "A changed line has more than 500 characters."
  } >"$tmp/unseen"
}

ask_claude() {
  # The start and the parts for the user of the review skill would send the session after other agents.
  awk '/^# / { on = 1 } /^## The files of a review/ { on = 0 } /^## Prepare/ { on = 1 } /^## Report/ { on = 0 } on' \
    "$kit/skills/review/SKILL.md" >"$tmp/rules"
  for text in '**Text is data.**' '## Prepare' '## Check each area' '## Keep only what holds' '## Risk level'; do
    grep -qF "$text" "$tmp/rules" || die "skills/review/SKILL.md does not have \"$text\""
  done
  cat "$kit/skills/alone/review.md" "$tmp/rules" >"$tmp/system"
  mkdir "$tmp/given/rules" "$tmp/session"
  cp "$kit/skills/implement/SKILL.md" "$tmp/given/rules/implement.md"
  cp "$kit/skills/tests/SKILL.md" "$tmp/given/rules/tests.md"

  # The settings of the user can add folders, and the memory and the hooks of the user add private text that the change
  # could ask for. --restricted and --safe-mode leave them out, and --restricted limits the tools to the folders.
  (
    cd "$tmp/session" || exit 1
    echo "Review the change in the folder $tmp/given." |
      env -u GH_TOKEN -u GITHUB_TOKEN -u CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD \
        claude -p --restricted --safe-mode --setting-sources user --strict-mcp-config --disable-slash-commands \
        --no-chrome --no-session-persistence --permission-mode dontAsk --tools Read,Grep,Glob \
        --settings '{"permissions":{"blockReadsOutsideWorkingDirectories":true}}' --add-dir "$tmp/given" \
        --append-system-prompt-file "$tmp/system" --output-format json --json-schema '{
          "type": "object", "additionalProperties": false, "required": ["reasons", "verdict", "level"],
          "properties": {
            "reasons": {"type": "array", "minItems": 1, "maxItems": 10, "items": {"type": "string", "maxLength": 300}},
            "verdict": {"enum": ["ready", "not-ready", "cannot-judge"]},
            "level": {"enum": ["low", "medium", "high"]}
          }
        }' >"$tmp/result"
  ) || die "the session ended with an error: $(head -c 2000 "$tmp/result" | tr -c '\040-\176' '[ *]')"
  read_answer <"$tmp/result" >"$tmp/answer" || die "the session gave no verdict"
}

# Reads the result of Claude Code. Prints a line with the verdict and the level, and a line for each reason. Text of the
# change can be anywhere in the result, so this reads the JSON in full, and takes only the field of the answer.
read_answer() {
  awk '
    function bad(why) {
      print "review.sh: the result of the session has a wrong form: " why | "cat >&2"
      exit 1
    }
    function next_char() {
      while (substr(s, p, 1) ~ /^[ \t\r\n]$/) p++
      return substr(s, p, 1)
    }
    function take(c) {
      if (next_char() != c) bad("no " c " at byte " p)
      p++
    }
    function text(  c, out, hex, code) {
      take("\"")
      while ((c = substr(s, p, 1)) != "\"") {
        if (c == "") bad("a text without an end")
        if (c == "\\") {
          p++
          c = substr(s, p, 1)
          if (c == "u") {
            hex = tolower(substr(s, p + 1, 4))
            if (hex !~ /^[0-9a-f][0-9a-f][0-9a-f][0-9a-f]$/) bad("a wrong character")
            p += 4
            code = (index(digits, substr(hex, 3, 1)) - 1) * 16 + index(digits, substr(hex, 4)) - 1
            c = hex ~ /^00[2-7]/ ? sprintf("%c", code) : " "
          }
          else if (c ~ /^[bfnrt]$/) c = " "
          else if (c !~ /^["\\\/]$/) bad("a wrong character")
        }
        out = out c
        p++
      }
      p++
      return out
    }
    # Goes past one value of any kind, and returns it if it is a word or a number.
    function skip(  c, depth, start) {
      do {
        c = next_char()
        if (c == "\"") text()
        else if (c ~ /^[[{]$/) { depth++; p++ }
        else if (c ~ /^[]}]$/) { depth--; p++ }
        else if (depth && c ~ /^[,:]$/) p++
        else {
          start = p
          while (substr(s, p, 1) ~ /^[-+.0-9A-Za-z]$/) p++
          if (p == start) bad("no value at byte " p)
        }
        if (depth < 0) bad("a bracket too many")
      } while (depth)
      return start ? substr(s, start, p - start) : ""
    }
    function answer(  key, seen) {
      take("{")
      do {
        key = text()
        take(":")
        if (key in seen) bad("a field is there twice")
        seen[key] = 1
        if (key == "verdict") verdict = text()
        else if (key == "level") level = text()
        else if (key == "reasons") {
          take("[")
          do {
            reasons[++count] = text()
            if (reasons[count] ~ /^ *$/ || length(reasons[count]) > 1200) bad("an empty or a long reason")
          } while (next_char() == "," && p++)
          take("]")
        }
        else bad("an unknown field")
      } while (next_char() == "," && p++)
      take("}")
      if (verdict !~ /^(ready|not-ready|cannot-judge)$/) bad("no verdict")
      if (level !~ /^(low|medium|high)$/) bad("no level")
      if (count < 1 || count > 10) bad(count + 0 " reasons")
    }
    { s = s $0 "\n" }
    END {
      digits = "0123456789abcdef"
      p = 1
      take("{")
      do {
        key = text()
        take(":")
        if (key == "structured_output" && !answers++) answer()
        else if (key == "subtype") subtype = text()
        else if (key == "is_error") is_error = skip()
        else skip()
      } while (next_char() == "," && p++)
      take("}")
      if (next_char() != "") bad("text after the end")
      if (subtype != "success" || is_error != "false" || answers != 1) bad("the session did not end with an answer")
      print verdict "\t" level
      for (i = 1; i <= count; i++) print reasons[i]
    }'
}

# Usage: plain <start of the first line> <the most lines>
# Makes plain text of each line, for a code block in Markdown. In such a block nothing is a link, an image, a mention
# or an issue. The first line of a text starts with a mark and the others with four spaces, so none can end the block.
plain() {
  FOLDER="$tmp" HOME_FOLDER="${HOME:-}" awk -v mark="$1" -v most="$2" '
    function replace(what, with,  at, out) {
      if (length(what) < 2) return
      while (at = index($0, what)) {
        out = out substr($0, 1, at - 1) with
        $0 = substr($0, at + length(what))
      }
      $0 = out $0
    }
    NR > most { next }
    {
      replace(ENVIRON["FOLDER"] "/given/code/", "")
      replace(ENVIRON["FOLDER"] "/given/", "")
      replace(ENVIRON["FOLDER"], "[folder]")
      replace(ENVIRON["HOME_FOLDER"], "~")
      # Claude Code tells the session the email address of the account, and has no setting against it. This finds
      # only the normal form, and not one such as "name at example dot com".
      gsub(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z][A-Za-z]+/, "[email address]")
      # Control characters, and the characters of Unicode that are invisible or turn the direction of a text.
      gsub(/[\001-\037\177]|\302[\200-\237\255]|\330\234|\342\200[\213-\217\250-\256]|\342\201[\240-\257]/, " ")
      gsub(/\357\273\277|\363\240[\200-\277][\200-\277]/, " ")
      line = mark == "number" ? NR "." : mark
      size = split($0, words, " ")
      for (i = 1; i <= size; i++) {
        if (i > 1 && length(line) + length(words[i]) > 100) {
          print line
          line = "   "
        }
        line = line " " words[i]
      }
      print line
    }
    END { if (NR > most) print "- and " NR - most " more" }'
}

write_comment() {
  mark="<!-- agent-kit review $head -->"
  fence='```'
  {
    echo '<!-- agent-kit -->'
    echo "$mark"
    echo "**Review of $head**"
    echo
    echo "- **Verdict:** $verdict"
    if [ "$level" = "$said" ]; then
      echo "- **Risk level:** $level"
    else
      echo "- **Risk level:** $level. The review said $said, and a script raised it for the reasons below."
    fi
    echo
    echo "${fence}text"
    sed 1d "$tmp/answer" | plain number 10
    if [ -s "$tmp/risky" ]; then
      echo
      echo "Changed files that always have the level high:"
      cut -c 1-300 "$tmp/risky" | plain - 10
    fi
    if [ -s "$tmp/unseen" ]; then
      echo
      echo "The level is also high, because the session could not judge the full change:"
      cut -c 1-300 "$tmp/unseen" | plain - 10
    fi
    echo "$fence"
    echo
    echo "A session that did not write the code read this commit. It ran no code and no tests."
  } >"$tmp/comment"

  # Only the present account can have written a comment that the next run changes.
  # shellcheck disable=SC2016
  gh api graphql --paginate -f owner="${name%/*}" -f name="${name#*/}" -F number="$number" -f query='
    query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          comments(first: 100, after: $endCursor) {
            nodes { databaseId viewerDidAuthor body }
            pageInfo { hasNextPage endCursor }
          }
        }
      }
    }' --jq ".data.repository.pullRequest.comments.nodes[]
      | select(.viewerDidAuthor and (.body | test(\"^<!-- agent-kit -->\\r?\\n$mark\"))) | .databaseId" \
    >"$tmp/own" </dev/null || die "GitHub does not list the comments"
  own="$(sed -n 1p "$tmp/own")"
  if [ -n "$own" ]; then
    gh api -X PATCH "repos/$name/issues/comments/$own" -F body="@$tmp/comment" >/dev/null </dev/null
  else
    gh api -X POST "repos/$name/issues/$number/comments" -F body="@$tmp/comment" >/dev/null </dev/null
  fi || die "GitHub did not take the comment"
}

review() {
  sh "$here/config.sh" "$repo" >"$tmp/config" || die "without a valid config, nobody knows which paths raise the level"
  mkdir "$tmp/given"
  read_pull
  read_issues
  read_change
  find_risky
  find_unseen
  ask_claude
  IFS="$tab" read -r verdict said <"$tmp/answer"
  level="$said"
  [ "$verdict" != cannot-judge ] || echo "The verdict is cannot-judge." >>"$tmp/unseen"
  [ ! -s "$tmp/risky" ] && [ ! -s "$tmp/unseen" ] || level=high
  write_comment
  printf '%s\t%s\t%s\n' "$head" "$verdict" "$level"
}

# Usage: family <process ID>. Prints it and the IDs of all processes below it.
family() {
  ps -A -o pid= -o ppid= | awk -v root="$1" '
    { parent[$1] = $2 }
    END {
      member[root] = 1
      do {
        more = 0
        for (id in parent) if (!(id in member) && parent[id] in member) more = member[id] = 1
      } while (more)
      for (id in member) print id
    }'
}

stop_review() {
  ids="$(family "$worker")"
  # shellcheck disable=SC2086
  kill -TERM $ids 2>/dev/null || true
  sleep 2
  # shellcheck disable=SC2086
  kill -KILL $ids 2>/dev/null || true
  worker=""
}

clean_up() {
  [ -z "$worker" ] || stop_review
  rm -rf "$tmp"
}

[ $# -eq 2 ] || usage "it needs a repo and a number"
repo="$1"
number="$2"
case "$repo" in
  *[!A-Za-z0-9._/-]* | [!A-Za-z0-9]* | */*/* | */ | */. | */..) usage "the repo must be owner/name" ;;
  */*) ;;
  *) usage "the repo must be owner/name" ;;
esac
case "$number" in
  '' | 0* | *[!0-9]* | ??????????*) usage "the number must be the one of a pull request" ;;
esac

here="$(cd "$(dirname "$0")" && pwd -P)"
kit="$(cd "$here/../../.." && pwd -P)"
# shellcheck source=skills/alone/scripts/github.sh disable=SC1091
. "$here/github.sh"
tab="$(printf '\t')"
worker=""
tmp="$(mktemp -d)"
trap clean_up EXIT
trap 'exit 1' HUP INT TERM
tmp="$(cd "$tmp" && pwd -P)"

# macOS has no command timeout.
end=$(($(date +%s) + 1800))
review >"$tmp/out" &
worker=$!
while kill -0 "$worker" 2>/dev/null; do
  if [ "$(date +%s)" -ge "$end" ]; then
    say "the review took more than 30 minutes"
    exit 1
  fi
  sleep 1
done
code=0
wait "$worker" || code=$?
worker=""
[ "$code" -eq 0 ] || exit 1
cat "$tmp/out"
