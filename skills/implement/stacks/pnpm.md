# pnpm

Use when: the project has a `pnpm-lock.yaml`.

## Commands

- Use only pnpm. Never run `npm install`, `npx` or `yarn`, because they write another lockfile. Use `pnpm exec` for an
  installed tool, and `pnpm dlx` for one that is not.
- Add a package with `pnpm add`, not by hand in `package.json`. Commit `pnpm-lock.yaml` in the same change, and never
  edit it by hand.
- In a workspace, run a command for one package with `pnpm --filter <name>`.

## Dependencies

- Before you add a package, check that the platform or an installed package does not already do the job. Say in the
  report why you added it.
- Declare each package that you import in the `package.json` of the package that imports it. If an import fails,
  add the missing dependency. Do not turn on `shamefullyHoist`.
- Refer to a package of the workspace with `workspace:*`. If several packages share a version, put it in a catalog and
  refer to it with `catalog:`.

## Settings and safety

- Settings live in `pnpm-workspace.yaml`, and `.npmrc` holds only registry and login settings. An older pnpm differs, so
  check the version of the project first.
- pnpm blocks the install scripts of dependencies. If a package needs one, ask the user before you add it to
  `allowBuilds`. Never use `dangerouslyAllowAllBuilds`.
- New versions wait for `minimumReleaseAge`. Do not lower it to get a package sooner.
- If the lockfile does not match in CI, run `pnpm install` and commit the result. Do not turn off the frozen lockfile.
