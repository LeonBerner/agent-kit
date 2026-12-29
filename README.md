<img src="assets/banner.svg" alt="agent-kit: opinionated skills, subagents and working rules for coding agents" width="100%">

# agent-kit

Opinionated skills, subagents and working rules for coding agents, as one Claude Code plugin.

The owner makes this kit for their own work, so its style and its rules are the opinions of one person. You can use it,
and you can [suggest changes](CONTRIBUTING.md). It comes without a guarantee, so read the [known limits](#known-limits)
first.

## Install

The plugin needs only Claude Code, git, a POSIX shell and the standard Unix tools. Use Claude Code 2.1.295 or later. An
older version also loads the kit, but it lets a command or a new file of `kit:attacker` through if the hook that checks
it fails or takes too long.

Optional: [Colima](https://github.com/abiosoft/colima) and the Docker command, for the virtual machine of the
[mode `attack`](#choose-what-the-attacker-does). The machine is apart from your other Colima profiles. The kit does not
install Colima.

On a machine with a clone, add the clone. Claude Code then reads your working copy.

```sh
claude plugin marketplace add <path of the clone>
claude plugin install kit@agent-kit
```

To load your edits from a clone, start a new session or run `/reload-plugins`.

On another machine, install from GitHub with [scripts/install.sh](scripts/install.sh):

```sh
curl -fsSL https://raw.githubusercontent.com/LeonBerner/agent-kit/main/scripts/install.sh | sh
```

The script runs these two commands, which you can also run yourself:

```sh
claude plugin marketplace add LeonBerner/agent-kit
claude plugin install kit@agent-kit
```

## First use

In a project with git, type these in order:

1. `/kit:plan <what you want to build>` asks you what is open, and saves the plan as issues or as a markdown file.
2. `/kit:lead <the plan or the epic>` builds each task on a branch of its own, and reports what to check and to merge.
3. `/kit:review <branch or pull request>` reviews a change that did not come from `/kit:lead`. It starts a `kit:reviewer`
   only if the session made the change or saw how it was made. If not, the session reviews it itself.
4. `/kit:cleanup` lists what earlier work left on the machine, and removes what you choose.

## Update

To update an install from GitHub, run [scripts/update.sh](scripts/update.sh), then start a new session:

```sh
curl -fsSL https://raw.githubusercontent.com/LeonBerner/agent-kit/main/scripts/update.sh | sh
```

**Known problem:** `claude plugin marketplace update agent-kit` fails with "GitHub didn't say whether this is still
the same repository". This repo uses the SHA-256 object format of git, and Claude Code cannot refresh a marketplace
from such a repo. After the error, `claude plugin update` can say that an old version is the latest. See
[anthropics/claude-code#117873](https://github.com/anthropics/claude-code/issues/117873).

The script tries the normal update first. If it gets this error, it removes the marketplace and the plugin, and
installs them again for your user. To do the same yourself:

```sh
claude plugin marketplace remove agent-kit
claude plugin marketplace add LeonBerner/agent-kit
claude plugin install kit@agent-kit
```

### If each command is blocked

The hook `attacker-rules.sh` runs before each Bash and Write call of every session. If it fails or takes more than 30
seconds, Claude Code blocks the call, also if the call is not from the attacker. The message names the hook:

```text
PreToolUse:Bash hook error: [sh "${CLAUDE_PLUGIN_ROOT}/hooks/attacker-rules.sh"]: failed; blocking because onFailure is "block"
```

If the message says `timed out` and not `failed`, the machine was probably very busy, so try again first.

If it says `failed`, the folder of the kit is probably gone. For example, an update removed the old folder while a
session was open, or you moved the clone. Claude cannot repair this, because its commands are blocked too:

1. Start a new session, or run `/reload-plugins` in the open one.
2. If the calls are still blocked, run `claude plugin marketplace remove agent-kit` in a terminal, install the plugin as in
   [Install](#install), and repeat step 1.
3. If that does not help, run `claude plugin disable kit@agent-kit` in a terminal, and repeat step 1.

## Uninstall

To remove the plugin:

```sh
claude plugin uninstall kit@agent-kit
```

## Commands

| Command | What it does |
| --- | --- |
| `test/smoke.sh` | Runs the checks that need no model and no virtual machine. Run it before each commit. On Linux, it needs [bubblewrap](https://github.com/containers/bubblewrap), the command `bwrap` |
| `test/attack-box.sh` | Tests the virtual machine for attacks, in about 10 minutes. It needs macOS and Colima. Run it after a change of `attack-box.sh` or `attack.Dockerfile` |
| `claude --plugin-dir .` | Starts a session with the kit from this clone, without an install |
| `test/triggers.sh` | Asks a real model the requests in `evals/`, and shows if the right skills start, for about 4 USD. Run it when you change the `description` of a skill |

[AGENTS.md](AGENTS.md) has the rules for a change to this repo.

## Settings

The plugin cannot set these. Add them to `~/.claude/settings.json`:

```json
{
  "attribution": false
}
```

This turns off the `Co-Authored-By` trailer, the pull request text and the session link. It needs Claude
Code 2.1.281 or later. If a project wants attribution, set `attribution` in its `.claude/settings.json`,
which has priority over the user settings.

To keep the rest and turn off only the link to the session, use this instead:

```json
{
  "attribution": {
    "sessionUrl": false
  }
}
```

Claude Code asks for that link only in a cloud session or with Remote Control. The kit also tells Claude to leave it out,
and [a hook](#turn-off-a-check-in-a-project) checks this.

### Let agents write in the folder of an effort

`/kit:lead` makes a temporary folder for each effort, `kit-<name>-<random>`, and its agents write there. In a permission
mode that asks, such as `default` or `acceptEdits`, Claude Code asks for each of these files, and `dontAsk` refuses
them. This rule allows them, for the main session and for its agents. On macOS:

```json
{
  "permissions": {
    "allow": ["Edit(//private/var/folders/*/*/T/kit-*-*/**)"]
  }
}
```

On Linux, the rule is `Edit(//tmp/kit-*-*/**)`.

**Compare the rule with your folder,** because `TMPDIR` can name another place. The folder that `effort.sh begin` prints
decides. It is directly below the path that this command prints. Let Claude run the command, because Claude Code can use
another `TMPDIR` in a sandbox than your terminal:

```sh
(cd "${TMPDIR:-/tmp}" && pwd -P)
```

If that is another place, take this path, put one more `/` before it, and add `/kit-*-*/**` after it.

The rule lets each session of Claude Code create, change and read files in the folder of each effort, with the file tools
and with a redirect such as `echo x > <file>`. It does not cover a file beside such a folder, also not through `..` or a
link. `/kit:lead` has the instruction to make its worktrees outside this folder, and `effort.sh` refuses to note one in it,
so that edits to the code of your project still ask. If a worktree is there anyway, the rule also covers that code.

The rule goes by the name only. On Linux, `/tmp` is shared, so another user can also make a folder with such a name
there.

Claude Code still asks, or refuses in `dontAsk`, in these cases:

- **Commands that read, such as `cat` and `ls`:** to allow them too, add the same rule with `Read` in place of `Edit`.
- **Commands that change files, such as `mkdir`, `cp` and `rm`:** only `acceptEdits` runs them without a question.
- **Scripts and other programs that write there:** they need a rule of their own, such as for `Bash`.
- **The short path on macOS:** the rule does not match `/var/folders/…` without `/private`, as `$TMPDIR` has it.

This is what Claude Code 2.1.352 did on macOS. Its docs do not promise that an `Edit` rule also covers the Read tool, or
that `acceptEdits` runs these commands there, so another version can differ. The rule for Linux is not tested.

## What is in it

| Part | Use |
| --- | --- |
| `/kit:writing` | Write in the style of the repo, in your own, or in the one of the kit, [in this order](#use-another-style) |
| `/kit:plan` | Spar about an effort, resolve the open questions, and split it into tasks that a person can review. Saves an epic with linked issues, or a markdown file |
| `/kit:lead` | Take a plan, an epic or a set of issues to the end, with an implementer for each task, a test writer first if the task is risky, and a reviewer before the pull request if the change needs one. If you allow it, it writes the status to the issues and closes them after the merge. After the reviewer, an attacker looks at a change to login, permissions, or input that an attacker controls. At the end, it removes what the effort left on the machine, and reports what stays and how much the shared caches grew. Claude cannot start it by itself, so type the command |
| `/kit:implement` | Design and write code with a domain core, ports and adapters |
| `/kit:tests` | Write few, useful and fast tests, and report how long the suite takes. `/kit:tests clean up` proposes which tests to delete, merge or speed up, and changes only what you approve |
| `/kit:prototype` | See how a design could look, compare variants, and iterate in a Claude artifact. The agreed version goes on a `prototype/<name>` branch |
| `/kit:design` | Design a user interface that belongs to one product and does not look generated |
| `/kit:review` | Review a change against its spec, compatibility, blast radius, security, performance and principles, and give it a risk level. Then send an attacker, if the change is to login, permissions, or input that an attacker controls |
| `skills/review/scripts/attack-box.sh` | Run attack scripts against a project in a virtual machine. The machine has internet while it sets up the project, and the script cuts the network before the first attack. The machine goes away after use, and only a disk with the downloaded images stays. `attack-box.sh delete` removes the disk |
| `/kit:cleanup` | Find what earlier work left on the machine, also of a session that crashed: worktrees, efforts, things in Docker, programs, temporary folders of sessions and shared caches. It shows the size, the age and what gets lost, recommends only what is old and holds no work, and removes only what you choose. It looks for worktrees and programs in the present folder, or in the one that you name, such as `/kit:cleanup ~/dev`. The rest is from the whole machine, also the programs of an effort. If you choose an effort, its programs stop, and its worktrees, its things in Docker and its temporary folder go too. The list names them. Claude cannot start it by itself, so type the command |
| `skills/cleanup/scripts/effort.sh` | `/kit:lead` runs it to note what an effort makes on the machine, and to remove it at the end: programs, things in Docker, worktrees and a temporary folder. It refuses to continue or to remove an effort while another Claude Code session of it still runs. All that can hold work stays, and the report names it. A container also stays if it has the label of the effort only from its image. It also says how much each shared cache grew. If you do not let `/kit:lead` write to the issues, it keeps the status of the tasks in the state file of the effort, and only this machine can continue |
| `skills/cleanup/scripts/caches.sh` | Show the size of the shared caches of Go, Docker builds, npm, pnpm, Gradle, Maven and Kotlin/Native, with the command that cleans each one and what that command deletes. It deletes nothing itself |
| `skills/cleanup/scripts/find.sh` | List what earlier work left on the machine: worktrees, efforts, temporary folders of sessions, programs, things in Docker and shared caches. Each one has its size, its age, what gets lost and the command that removes it. For an effort, this includes its worktrees and its things in Docker. It only reads |
| `skills/cleanup/scripts/remove.sh` | Remove one thing from that list, if it did not change since then. For a Docker volume, it only checks that the volume is the same one and that no container uses it. `find.sh` prints the whole command |
| `skills/cleanup/scripts/choice.sh` | Give the things in that list numbers, and remove the ones that the user chose, after a second look. `/kit:cleanup` runs it |
| `/kit:commit` | Branch, commit and title a pull request |
| `kit:researcher` | The agent that `/kit:plan` and `/kit:lead` start, to answer one question with sources |
| `kit:critic` | Look for gaps, wrong facts and work that makes no sense in a plan, before anybody builds it. It cannot change files |
| `kit:test-writer` | Write the failing tests for one task before its code, and change test files only. `/kit:lead` starts it for a behavior change that a person must read closely, and for a risky bug fix. The implementer cannot change these tests. `/kit:tests clean up` starts it to propose a cleanup, and to make the changes that you approve |
| `kit:implementer` | Build one task from an approved plan, or one issue, with a fresh context |
| `kit:reviewer` | The agent that `/kit:review` and `/kit:lead` start, with read-only tools and a fresh context |
| `kit:attacker` | The agent that `/kit:review` and `/kit:lead` start after the reviewer, to break a change to login, permissions, or input that an attacker controls. [Its mode](#choose-what-the-attacker-does) is a setting. It attacks only in the machine of `attack-box.sh`, and says for each attack if it is proven. It fixes nothing |
| `skills/alone/scripts/alone.sh` | [Work alone](#let-the-kit-work-alone): build the next issue with the label `kit-ready`, and show, stop or allow runs. `skills/alone/alone.md` tells such a run how to work without a person, and `status.sh` beside the script prints the status |
| `skills/alone/scripts/config.sh` | Check the config for the work alone, and print each setting and where it comes from. `skills/alone/example.conf` explains the keys |
| `skills/alone/scripts/next.sh` | `alone.sh` runs it to choose the next issue, and to claim it on GitHub |
| `skills/alone/scripts/review.sh` | Review one pull request on GitHub in a separate session that only reads, and write the verdict and the risk level in a comment. `skills/alone/risky-paths` lists the files that raise the level to `high`, and `skills/alone/review.md` has the instructions for the session |
| `hooks/rules.md` | Four working rules that load in every session |
| `hooks/git-rules.sh` | Block a commit on the default branch and a push that changes it, ask you before Claude merges a pull request, and make Claude fix a title that is not a Conventional Commit, [unless you use another format](#use-another-style), or a commit with a link to a Claude artifact. It also makes Claude remove a link to a session of Claude Code or Codex from a commit, the body of a pull request, an issue or a comment |
| `hooks/attacker-rules.sh` | Block each command and each file of `kit:attacker` that is not an attack in the machine, and let it attack there without a permission question. If the hook fails, [the call is blocked](#if-each-command-is-blocked) |

## Use another style

The kit writes in about 80% Simplified Technical English, and gives commits and pull requests the title of a
Conventional Commit. Another style wins, in this order:

1. **The style of a repo:** describe it in its `AGENTS.md`, `CLAUDE.md`, `CONTRIBUTING.md`, a style guide in `docs/`, a
   template for issues or pull requests, or a config such as commitlint.
2. **Your own style:** describe it in `~/.claude/CLAUDE.md`. It applies in each repo that documents none.

If your style leaves a point open, the kit decides that point.

A hook checks the titles, and it cannot read your style. If your titles are not Conventional Commits, also set
[`KIT_ANY_TITLE`](#turn-off-a-check-in-a-project):

- **For the format of a repo:** in the `.claude/settings.json` of that project.
- **For your own format:** in `~/.claude/settings.json`. This turns the title check off in all projects.

Until then, Claude gets a message after each commit. The message says not to rewrite a title that follows your format.

## Turn off a check in a project

Add the variable to `.claude/settings.json` in the project, then start a new session:

```json
{
  "env": {
    "KIT_ANY_TITLE": "1",
    "KIT_ALLOW_DEFAULT_BRANCH": "1",
    "KIT_ALLOW_MERGE": "1",
    "KIT_ALLOW_ARTIFACT_LINKS": "1",
    "KIT_ALLOW_SESSION_LINKS": "1"
  }
}
```

The checks cover only the commands that Claude runs. The title check runs after the commit.

`KIT_ALLOW_SESSION_LINKS` allows links to a session. Without it, the check runs after the command, so the link can be
public for a moment. It reads the last commit, and the body of the pull request of the present branch, or of the one that
stands directly after `gh pr edit`. For an issue or a comment, it reads only the text of the `gh` command. So it does not
see a link in a file for `--body-file`, or one that goes through `gh api`, an MCP tool or the tool of another git host. It
also does not see a `gh` command after a heredoc.

`KIT_ALLOW_DEFAULT_BRANCH` allows a commit on the default branch, and a push that changes this branch on the remote.
Without it, only the first push goes through, because a new repo needs it. The check covers only a push to the remotes
`origin` and `upstream`, so a deploy such as `git push heroku main` runs.

This check is a help against a mistake, and not a border. For example, it does not see a commit or a push in a folder
from a variable, such as `cd "$DIR"`, after a heredoc, in an `if` or in a script. It also does not see a push to a URL,
or of a branch from a variable, such as `git push origin "$BRANCH"`. To protect the branch, turn on branch protection on
the git host, such as
[on GitHub](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches).

Without `KIT_ALLOW_MERGE`, Claude Code asks you before each of these commands, also in auto mode and for a subagent:
`gh pr merge`, `gh stack merge`, `gs merge`, `glab mr merge`, `glab mr accept`, `fj pr merge` and `tea pulls merge`. If
nobody can answer, such as in a run with `-p`, the command does not run. With the variable, a rule under
`permissions.ask` in your own settings still asks.

This check is no border either. For example, it does not see a merge through an MCP tool, in a script or in `bash -c`,
after a heredoc, behind a wrapper such as `sudo`, `env`, `xargs` or `timeout`, through `gh api`, with an alias of your
own, or as a push to the default branch.

## Choose what the attacker does

`KIT_ATTACKER_MODE` sets what happens after the review of a change to login, permissions, or input that an attacker
controls:

| Value | What happens |
| --- | --- |
| `look` | The default. The attacker only reads the code, and lists the openings that it sees |
| `attack` | The attacker runs attacks against the project in a virtual machine of its own |
| `off` | `/kit:lead` and `/kit:review` start no attacker |

An unknown value works as `look`, and the report says so. Add the variable to `.claude/settings.json` in the project, or
to `~/.claude/settings.json` for all your projects, then start a new session:

```json
{
  "env": {
    "KIT_ATTACKER_MODE": "attack"
  }
}
```

The mode `attack` needs:

- Colima, the Docker command and `nc`
- 5 GB of available memory, and a download of several GB at the first start
- a script `.kit/attack-setup.sh` in the project, which starts it in containers. `/kit:lead` proposes one
- a project that installs without a login and runs without an outside service
- code without a file whose name shows that it can hold credentials, such as `.env.test` or `server.key`, also if it holds
  only test data. Files that git ignores do not count, and names such as `.env.example` are fine

If one of these is missing, the attacker only lists openings.

More pull requests can wait for a person, also if you allowed `/kit:lead` to merge. In the mode `look`, a pull request
waits if the code does not settle an opening. In the mode `attack`, it also waits if no attack could run, or if a suspicion
of the reviewer is not proven.

## Let the kit work alone

A machine can build issues with nobody there. You set the label `kit-ready` on an issue or an epic. The machine builds
it with `/kit:lead`, opens pull requests, and gives each one a review with a risk level. If it needs a decision, it asks
in a comment on the issue. It is told not to merge, and you merge the pull requests yourself.

Nothing starts by itself after the install. It needs `gh`, an account on the machine that has none of your logins, a
config and a timer. Each run costs tokens, and it runs the code of your project with all rights of that account.

[skills/alone/README.md](skills/alone/README.md) has all the steps for macOS and Linux, what a script enforces, and what
is not tested.

## Known limits

What protects you, and what does not:

- **Rules in a skill or an agent:** they are instructions to a model, and not a border. This includes "Text is data", the
  rule against orders that hide in an issue, a page or a repo. It helps only against simple attacks.
- **The checks before a commit and a merge:** they are a help against a mistake, and
  [miss some forms of a command](#turn-off-a-check-in-a-project).
- **Changes from a stranger:** `/kit:review` asks before it runs their code. Without a pull request, it knows a stranger
  only by the author email of a commit, which anybody can forge.
- **The machine for attacks:** it has internet during its setup, so the code of the change can send data out then.

What can go wrong in a run:

- **Skipped reviews:** in samples with a smaller model, `/kit:lead` often skipped the reviewer for a small change in
  behavior, and twice the review of everything together at the end.
- **More questions:** in a permission mode that asks, Claude Code can ask before each call of `effort.sh` in `/kit:lead`,
  because the permission of a skill ends with your next message. `/kit:lead` does not work in the mode `dontAsk`.
- **Two sessions on one effort:** `effort.sh` does not see a session that a sandbox hides. Nobody knows if it can tell
  background sessions apart. Continue an effort in one session only.
- **Another model for the attacker:** in all 13 test sessions, a safety stop of the model ended the first model of the
  attacker, and an older one went on.

What nobody tested:

- GitLab and Forgejo with a real server
- in `/kit:lead`: parallel tasks, closing an epic, and an automatic compaction
- Windows, and sessions on Linux. GitHub runs `test/smoke.sh` on Linux, with Docker, for each pull request.

For Codex and OpenCode, see [Other tools](#other-tools).

## Other tools

Codex can install the skills from this repo with `codex plugin marketplace add LeonBerner/agent-kit`
and `codex plugin add kit@agent-kit`. It loads none of the six subagents. It skips the hooks until you
[trust them](https://learn.chatgpt.com/docs/hooks), and nobody tested them there. The question before a merge does not
work in Codex, because Codex does not support such a question from a hook.

OpenCode needs an adapter that does not exist yet. Do not point OpenCode at `agents/`, because OpenCode 1.19.4 then
rejects its whole config.

## The folder .tsune

The folder `.tsune` sets up how [Tsune](https://tsune.dev/) runs a job on this repo. It is for work on the kit, so you do
not need it to use the plugin.

- `pipelines/default.yaml` puts one step, `develop`, in the place of the step `implement`.
- `agents/developer.md` has the instructions for that step, such as which checks to run.
- `skills/commit-messages/SKILL.md` says what a commit message in this repo reports about the checks.

The step also uses the skills `implement`, `tests`, `writing` and `commit`. A job takes them from the `~/.tsune` of the
person who runs it, and fails without them.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
