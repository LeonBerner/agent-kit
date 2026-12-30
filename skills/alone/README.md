# Let the kit work alone

You set the label `kit-ready` on an issue or an epic. A machine takes it, builds it with `/kit:lead`, and opens pull
requests. A separate session reviews each pull request and gives it a risk level. You merge. If the kit needs a
decision, it asks in a comment on the issue, and takes another issue at its next start.

## What can go wrong

- **It runs code with nobody there.** The tests and the installs of a project run with all rights of the account. So
  this account must hold nothing that reaches a live system.
- **It uses up your Claude limit or your money.** Each run starts real sessions of Claude Code, and each pull request
  gets one more for its review. A start that finds no issue starts no session.
- **It builds the wrong thing, or a hostile text steers it.** Read each pull request before you merge it.
- **It starts your workflows.** A push to a branch and a new pull request can start GitHub Actions, with the secrets
  that you give them.
- **A forbidden command gets through.** The kit has a list of commands that a run may not use. This list compares only
  the text of a command, so it is a help and not a border. The border is what the account can reach.

[What a script enforces](#what-a-script-enforces) says which rules you can rely on. The [known limits](#known-limits)
say what is not tested.

## Set it up

You need a Mac or a Linux machine that stays on and does not sleep. It needs git, the
[GitHub CLI](https://cli.github.com/) `gh`, and Claude Code 2.1.295 or later. It also needs the tools that your projects
use.

### 1. Make an account on the machine

Make a user account only for the kit, without administrator rights. On a Mac, use
[System Settings](https://support.apple.com/guide/mac-help/add-a-user-or-group-mchl3e281fc9/mac). The examples below use
the name `kit`.

Do not copy your logins, SSH keys or cloud credentials to it. A run can read each file of its account.

Do all steps below in a terminal of this account, except where a step names your own GitHub account.

### 2. Give it access to GitHub

The kit needs a GitHub identity that is not yours. Then GitHub can stop it, and the kit can tell your comments from its
own. If more than one machine works on the same repo, all of them must use the same identity.

**Recommended: a second GitHub account.** It is simpler, because `gh` keeps its login. GitHub allows
[one free machine account](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service) beside your own.

1. Create the account with a neutral name and a neutral email address.
2. Give it write access, and never admin access, to only the repos where the kit works. For a personal repo,
   [invite it as a collaborator](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/repository-access-and-collaboration/inviting-collaborators-to-a-personal-repository),
   and accept the invitation.
3. Log in as the second account, in the terminal of the account `kit`:

   ```sh
   gh auth login --hostname github.com --git-protocol https --web
   gh api user --jq .login
   ```

   The second command must print the name of the second account.

If `gh auth login --help` shows `--no-expiring`, add it to the first command. Newer versions of `gh` ask for a token
that they renew. The [manual](https://cli.github.com/manual/gh_auth_login) warns that an interrupted renewal can lose
the login, and the kit can stop `gh` at a time limit.

A fine-grained token does not work for a second account that is only a collaborator, as the
[limits of these tokens](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens)
say.

**The other way: a GitHub app.** Its rights are smaller, but you must renew its token yourself.

1. [Register the app](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app)
   with three repository permissions: "Contents", "Issues" and "Pull requests", each as "Read and write". It needs no
   webhook.
2. [Install it](https://docs.github.com/en/apps/using-github-apps/installing-your-own-github-app) on only the repos where
   the kit works.
3. Make a job that gives `gh` a new token before the old one ends.

**The kit has no such job, so you must solve this yourself.** A token of an app ends after one hour, and a run can take
longer. GitHub describes how to
[make a JSON Web Token with a Bash script](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/obtaining-a-json-web-token-jwt-for-a-github-app)
and how to
[get an access token with it](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-an-installation-access-token-for-a-github-app).
Your job can then try to give the access token to `gh auth login --with-token`. This last step is not tested. Do not use
the variable `GH_TOKEN`, because a run keeps the value from its start. Keep the private key of the app where the account
`kit` cannot read it.

### 3. Protect the default branch

Do this in your own GitHub account, for each repo.
[Create a branch ruleset](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository)
with these settings:

- **Enforcement status:** "Active"
- **Target branches:** the default branch
- **Bypass list:** empty
- **Require a pull request before merging:** on, with 1 required approval
- **Dismiss stale pull request approvals when new commits are pushed:** on
- **Restrict deletions** and **Block force pushes:** on, as they are by default

Classic branch protection does not count, because the kit reads only the rulesets. To check the result, use this command
with the name of your repo and of its default branch:

```sh
gh api repos/OWNER/NAME/rules/branches/main \
  --jq '.[] | select(.type == "pull_request") | .parameters.required_approving_review_count'
```

It must print 1 or more. The kit makes the same check before each build, but it does not see the bypass list or the
setting for stale approvals.

**The rule also holds for you.** Nobody can approve their own pull request, so you need somebody else for yours. If you
work alone, you can add "Repository admin" to the bypass list, with "For pull requests only". Do this only if the kit
has its own GitHub identity without admin rights. Never add the account or the app of the kit.

For a private repo on the free plan, GitHub offers no such protection. This repo needs the line `unprotected-repo` in
the config of step 5. Then only the machine stops a merge.

### 4. Install the kit and log in

1. [Install Claude Code](https://code.claude.com/docs/en/setup).
2. Install the kit from GitHub:

   ```sh
   curl -fsSL https://raw.githubusercontent.com/LeonBerner/agent-kit/main/scripts/install.sh | sh
   ```

3. Add the folder with the scripts to the `PATH`, in the profile of the shell, such as `~/.zprofile` or `~/.profile`:

   ```sh
   export PATH="$HOME/.claude/plugins/marketplaces/agent-kit/skills/alone/scripts:$PATH"
   ```

4. Open a new terminal, and log in to Claude Code. A session knows the email address of its Claude account, and could
   write it in a public comment. If you can, use an account with a neutral address.

   ```sh
   claude auth login
   claude auth status
   ```

5. Set the name and the address for the commits. For the address, you can use the
   [`noreply` address](https://docs.github.com/en/account-and-profile/how-tos/email-preferences/setting-your-commit-email-address)
   of the second GitHub account.

   ```sh
   git config --global user.name "NAME"
   git config --global user.email "ADDRESS"
   ```

**The path of step 3 stays the same after an update.** Do not use a path below `~/.claude/plugins/cache`, because it has
the version in it. If the path does not exist, this command shows the right folder as `installLocation`:

```sh
claude plugin marketplace list --json
```

### 5. Write the config

Copy the example, and open the copy in an editor:

```sh
mkdir -p ~/.config/agent-kit
cp ~/.claude/plugins/marketplaces/agent-kit/skills/alone/example.conf ~/.config/agent-kit/alone.conf
```

The smallest config that works is:

```ini
[machine]
account = separate

[start]
repo = OWNER/NAME
```

[example.conf](example.conf) explains each key. These need a decision:

| Key | What it decides |
| --- | --- |
| `machine.account` | `separate` says that the account has none of your logins. **No script checks this.** `own` allows your own account, and then a run can reach all that you can reach |
| `start.unprotected-repo` | A repo that starts without the ruleset of step 3. With `account = own`, each repo needs this line, because you can go past your own rules |
| `start.per-day` | How many issues and epics start in a day on this machine, 3 by default. The day is in UTC |
| `start.hours` | How long one build can take, 6 hours by default. The reviews are extra |
| `always-ask.path` | Paths that always get the risk level `high`, in addition to [risky-paths](risky-paths) |

A repo can have a file `.kit/alone.conf` on its default branch. It can set another label, add paths to `always-ask`, and
make `epics` and `hours` stricter.

For the repo of this kit, or for another repo that holds skills and agents, add this to its `.kit/alone.conf`:

```ini
[always-ask]
path = skills/
path = agents/
path = shared/
```

Then check the config. The command prints each setting and where it comes from, or the place that is wrong:

```sh
config.sh OWNER/NAME
```

If one file has an error, nothing starts, also not in the other repos.

### 6. Try one small issue by hand

1. Start the kit once, before any issue has the label:

   ```sh
   alone.sh run
   ```

   It must say `there is nothing to start`. It also makes the labels `kit-ready`, `kit-working` and `kit-waits` in each
   repo, and gives this machine a name.
2. The name is in the file `~/.local/state/agent-kit/alone/machine`, and the comments on GitHub show it. You can change
   it now. Each machine needs its own name, and in a public repo everybody can read it.
3. In your own GitHub account, write a small issue, such as one wrong sentence in a doc. Set the label `kit-ready` on
   it. If the account of the kit sets the label, nothing starts.
4. Run `alone.sh run` again. **This starts real sessions.** Keep the terminal open, because the run ends if you close
   it.
5. In a second terminal, use `alone.sh status` to see what happens.
6. At the end, look at the issue and the pull request. The pull request must have a comment with a verdict and a risk
   level. If something is wrong, read the last comment on the issue and the messages in the terminal.

Continue only after this worked.

### 7. Start it with a timer

The kit installs no timer. The examples below start it every 15 minutes. If a run still works, the timer starts no
second one.

A timer does not read the profile of your shell. So set these in the timer:

- **`PATH`:** the folders of `git`, `gh`, `claude` and the tools of your projects. `command -v git gh claude` shows the
  first three.
- **`XDG_CONFIG_HOME` and `XDG_STATE_HOME`:** only if your shell sets them, and then with the same values. If they
  differ, `alone.sh status` and `alone.sh stop` look at another folder and do not see the runs of the timer.

#### macOS

Save this as `~/Library/LaunchAgents/agent-kit.alone.plist`. Change `/Users/kit` and the `PATH` to yours. Write each
path in full, without `~` or `$HOME`.

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>agent-kit.alone</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/sh</string>
    <string>/Users/kit/.claude/plugins/marketplaces/agent-kit/skills/alone/scripts/alone.sh</string>
    <string>run</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/Users/kit/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>StartInterval</key>
  <integer>900</integer>
  <key>ExitTimeOut</key>
  <integer>300</integer>
  <key>StandardOutPath</key>
  <string>/Users/kit/Library/Logs/agent-kit-alone.log</string>
  <key>StandardErrorPath</key>
  <string>/Users/kit/Library/Logs/agent-kit-alone.log</string>
</dict>
</plist>
```

Check the file and load it, in a terminal on the desktop of the account `kit`:

```sh
plutil -lint ~/Library/LaunchAgents/agent-kit.alone.plist
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/agent-kit.alone.plist
```

This job works only while the account `kit` is logged in on the desktop. After a restart of the Mac, log in again. To
remove the job, first use `alone.sh stop`, and then `launchctl bootout "gui/$(id -u)/agent-kit.alone"`. `man
launchd.plist` and [Apple's
guide](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html)
explain the keys.

#### Linux with systemd

Save this as `~/.config/systemd/user/agent-kit-alone.service`. `%h` is the home folder. Change the `PATH` to yours.

```ini
[Unit]
Description=Build the next issue with agent-kit

[Service]
Type=oneshot
Environment="PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin"
ExecStart=/bin/sh %h/.claude/plugins/marketplaces/agent-kit/skills/alone/scripts/alone.sh run
# Code 6: another run works, or "alone.sh stop" prevents runs.
SuccessExitStatus=6
# After a stop, the script needs some minutes to set the state of the issue.
KillMode=mixed
TimeoutStopSec=300
```

Save this as `~/.config/systemd/user/agent-kit-alone.timer`:

```ini
[Unit]
Description=Start agent-kit every 15 minutes

[Timer]
OnCalendar=*:0/15

[Install]
WantedBy=timers.target
```

Then start the timer. The first command lets it work while nobody is logged in, and can need an administrator:

```sh
loginctl enable-linger
systemctl --user daemon-reload
systemctl --user enable --now agent-kit-alone.timer
```

To remove the timer, first use `alone.sh stop`, and then `systemctl --user disable --now agent-kit-alone.timer`. The
manual explains [timers](https://www.freedesktop.org/software/systemd/man/latest/systemd.timer.html),
[services](https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html) and
[how systemd stops one](https://www.freedesktop.org/software/systemd/man/latest/systemd.kill.html).

Without systemd, a line in the crontab of the account can start the same command, with a `PATH` line above it.

#### Check the timer without cost

Check that both logins work from the timer. While no open issue has the label `kit-ready`, start the job by hand, and
read its log. On macOS:

```sh
launchctl kickstart "gui/$(id -u)/agent-kit.alone"
tail ~/Library/Logs/agent-kit-alone.log
```

On Linux:

```sh
systemctl --user start agent-kit-alone.service
journalctl --user -u agent-kit-alone.service -n 20
```

It must say `there is nothing to start`. If it says `claude has no login here`, the timer cannot reach the login. Claude
Code describes [other ways to log in](https://code.claude.com/docs/en/authentication), such as `claude setup-token`.

## Use it each day

### Labels

| Label | Meaning | Who sets it |
| --- | --- | --- |
| `kit-ready` | The kit can build this. On an epic, it builds the whole epic | You |
| `kit-working` | A machine builds this now | The kit |
| `kit-waits` | The kit waits for you. The last comment says why | The kit |
| No label of the kit, after a run | It is built, and open pull requests name the issue | The kit |

All labels that begin with `kit-` belong to the kit. When a machine takes an issue, it removes all of them except
`kit-working`. So do not use such a name for something else.

The kit starts an issue only if all of these are true:

- It is open, and has no open blocker.
- Somebody who can write to the repo set the label, and not the account of the kit. With `account = own`, the kit also
  accepts a label that your own account set. A run uses the same account, so the list of forbidden commands refuses to
  change a label or to create an issue.
- Somebody who can write to the repo, or the kit, wrote the issue and each open sub-issue.
- No other machine works on it, on its epic or on its sub-issues.

If a rule stops an issue, a comment on it usually says why. For an issue of a stranger, write your own issue with the
same content.

### Answer a question

1. Read the last comment on the issue. It has the options and a recommendation.
2. Write your answer in a comment, from your own GitHub account, such as `1A`.
3. Set the label `kit-ready` again. The next run of any machine continues the work, and counts as one more start of the
   day.

If the comment has a part "For you to do", no run can do that part. Do it first. Set the label again only if work is
left.

### Review a pull request

The comment of the review has the commit, the verdict (`ready`, `not-ready` or `cannot-judge`), the risk level and the
reasons. The session that wrote it ran no code and no tests. It reads the issue, its epic, the questions of the kit and
the answers. It does not get an issue or a comment of somebody who cannot write to the repo.

A script raises the level to `high` in these cases, and the comment says which one it is:

- The change has a file from [risky-paths](risky-paths) or from `always-ask.path`, or a submodule.
- The diff has more than 50,000 bytes, or a changed line of more than 500 characters.
- The diff has a binary file, a NUL character, or text that is not UTF-8.
- The verdict is `cannot-judge`.

If somebody pushes a new commit, the review is old. For a new one, use this command with the GitHub account of the kit.
With another account, the review does not get the questions of the kit and your answers, and does not say so:

```sh
review.sh OWNER/NAME NUMBER
```

### Commands

| Command | What it does |
| --- | --- |
| `alone.sh status` | Shows what runs, what waits for you, the open pull requests, what stayed on this machine, and the starts of the day. It changes nothing |
| `alone.sh stop` | Ends the present run, sets `kit-waits` on its issue, and prevents new runs until you use `start`, also after a restart. It can take some minutes. It starts no review |
| `alone.sh start` | Allows runs again. It starts none itself |
| `alone.sh run` | Builds at most one issue. The timer uses it |

Each command is only for this machine. To stop all machines, use `alone.sh stop` on each one.

The exit codes are:

- **0:** done, also if there was nothing to do or if a question is open
- **1:** an error, a failed run, a run that lost its issue, a wrong `.kit/alone.conf` of a repo, or a `status` that is
  not complete
- **2:** wrong arguments
- **3:** the global config is wrong
- **6:** another run works, or `stop` prevents runs

### After a crash or a power cut

1. Use `alone.sh status`. It says `CRASHED` if the last run did not come to its end.
2. Wait for the next start of the timer, or use `alone.sh stop`. Both end the programs of that run and set `kit-waits`
   on its issue. `stop` leaves out the reviews.
3. Read the comment on the issue. It says if work is only on that machine.
4. Look at "STAYED ON THIS MACHINE" in `alone.sh status`. A folder with work that is not pushed stays until you delete
   it. Save what you need. Then use the command that `status` shows.
5. If you used `alone.sh stop`, use `alone.sh start`.
6. Set `kit-ready` again if work is left.

On macOS, the kit can only name some programs that a run left in the background, and you end them yourself. Containers
and other things of an effort can also stay. To remove them, start `claude` in the account `kit`, and use
`/kit:cleanup`.

If a machine never comes back, its issue keeps `kit-working`. Remove this label, and set `kit-ready` again. If the
machine comes back after that, its run changes no label, and its pull requests can stay open beside the ones of the new
run. If the machine only slept, its run says so in a comment. After a power cut there is no comment, so look at
`alone.sh status` there. It shows a folder with work that is not pushed.

The log of a run is in `~/.local/state/agent-kit/alone/logs`, for 30 days. It can hold private text, so do not publish
it.

### Update the kit

Stop the runs first, because the update can remove the folder of the kit for a moment, and a run still needs it:

```sh
alone.sh stop
curl -fsSL https://raw.githubusercontent.com/LeonBerner/agent-kit/main/scripts/update.sh | sh
alone.sh start
```

`stop` ends a run that works now. To keep that run, wait until `alone.sh status` shows none. Do not turn on the
automatic update of this marketplace. It is [off by default](https://code.claude.com/docs/en/discover-plugins).

## What a script enforces

"Script" means that code of the kit decides. "Help" means that a check exists, but it misses some cases. "Instruction"
means that a model reads the rule and can forget it.

| Rule | Who enforces it | What to know |
| --- | --- | --- |
| Only the issues of [Labels](#labels) start | Script | It asks GitHub again after its claim |
| One run at a time on a machine, and one machine for an issue | Script | The machines must use the same GitHub identity, and different names |
| The limit of the day and of the hours | Script | |
| The default branch is protected | Script, before each build | It sees that an approval is necessary, but not who can go past the rule |
| Nothing merges without an approval of somebody else | GitHub, with the ruleset of step 3 | In an `unprotected-repo`, only the next row is left |
| A run does not merge, push to the default branch, force a push, delete or archive things on GitHub, change a label, create an issue, or read `.env` files | Help: a list of forbidden commands, the hooks of the kit, and auto mode | The list and the hooks compare text. Auto mode is the judgment of a model |
| The build uses none of your own settings, hooks, MCP servers and connectors | Script, with options of Claude Code | It uses `.claude/settings.json` of the project, but not its `.mcp.json` |
| The review comes from another session, which cannot run code | Script, with options of Claude Code | |
| Certain files, and a change that the session cannot see in full, raise the risk level to `high` | Script | The level itself is the judgment of a model |
| The labels and a comment say how a run ended | Script | The text of a question is from a model |
| Work that is not pushed stays on the machine | Script | |
| A run does not change an `AGENTS.md` or a `CLAUDE.md`, a setting of a repo or a live system | Instruction | A change of these two files has the level `high` |
| A run asks, and does not guess | Instruction | |
| A run follows each step of `/kit:lead`, with its reviewers | Instruction | The separate review comes in each case |
| Comments have no private detail | Instruction | For the comment of a review, a script also removes the usual form of an email address |
| The account holds none of your logins | You | No script checks it |

## Known limits

- A run never merges, also not a change with the level `low`.
- A run changes no `AGENTS.md`, and only proposes a line for it.
- An epic with an open sub-issue in another repo does not start.
- The name of a task branch cannot begin with the name of the default branch, such as `main-menu`. The list of forbidden
  commands refuses its push.
- If the ruleset is missing, the kit sees this only after it took the issue. So this costs one start of the day.
- If GitHub gives no clear answer for one repo, it can happen that nothing starts in the other repos either.
- `alone.sh status` shows at most 50 entries of each kind for a repo.
- The path of the installed scripts is what Claude Code 2.1.352 uses. A later version can use another one.

There is no record of a test for these:

- a real timer, with `launchd`, systemd or cron, and the login of Claude Code from it
- a separate account on a machine, with a second GitHub account or with a GitHub app and a job that renews its token
- two real machines on the same repo
- the systemd files on this page, also not with a syntax check
