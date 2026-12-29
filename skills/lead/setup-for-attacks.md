# The setup for attacks

Step 6 is a step of "Before the first task".

If a task changes login, permissions, or input that an attacker controls, run `attacker-mode.sh`. It prints the mode of
the attacker, and a second line if the value of the setting is unknown. Do the rest of this section only in the mode
`attack`. If the project has a `.kit/attack-setup.sh`, or its `AGENTS.md` says that it gets none, do nothing.

- If `colima`, `docker` or `nc` is missing on this host, propose nothing. Tell the user that attacks will only be
  listed.
- If the project needs a login to install, or an outside service to run, it cannot start in the machine. Tell the user,
  and propose a line about it for the `AGENTS.md` of the project.
- In the root of the project, compare the names from `git ls-files -co --exclude-standard` with the list in
  `credential_files` of `attack-box.sh`. Do not open these files. An `.npmrc` counts only if
  `git grep --untracked -l _auth -- '*.npmrc'` prints it. If a name matches, the machine does not start. Name the files
  to the user, and propose nothing while they are there.
- In all other cases, propose the script to the user together with the other questions. Say what it starts, and which
  test users it prints. The section "The script of the project" in the `review` skill says what it must do.
  - After a yes, it is a small task before the others, and step 6 adds it to the record. Each task that needs an
    attacker depends on it. Give the `implementer` that section and the section "Attack in the machine", word for word.
    It runs `start` and then `stop` once, to show that the script works. At code 4 it stops and reports. It never runs
    `stop` with a name that is not its own.
  - After a no, propose a line about it for that `AGENTS.md` too, so that no session asks again.
