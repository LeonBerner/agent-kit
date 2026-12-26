# React

Use when: `package.json` has `react`. Read `typescript.md` too if the project uses TypeScript.

## The architecture in this framework

- React is an adapter. A component shows state and passes on what the user does. The rules live in plain functions
  that you can test without React.
- A custom hook connects the core to React. It holds no business rule of its own.
- Group files by feature, not by kind. Keep a component, its hook and its test together.
- Only the module that talks to the server knows the shape of the response. It converts it to the types of the
  domain.

## State

- Store the least that you can, and compute the rest during the render. Never keep the same fact twice.
- Keep state as close as possible to where it is used. Use context for what changes rarely, such as the theme.
- Data from the server is a cache, not state that you own. Use the router or the data library of the project. Do
  not copy the result into `useState`.
- Put state that a user wants to share or reload in the URL, such as a filter or a tab.
- Use one status, such as `idle`, `saving` or `failed`, not several booleans that can disagree.
- To reset a component, give it a new `key`.

## Effects

- Use an effect only to synchronize with something outside React. Do not use it to compute data or to react to a
  click.
- Each effect cleans up after itself. If you must fetch in an effect, ignore an answer that comes too late.
- Do not silence the lint rule for dependencies. Change the code so that the rule holds.

## Components

- For the look of a page or a component, follow the `design` skill. Search the shared components before you write one.
- A shared component knows nothing of the domain. It takes its look from tokens, and offers named variants instead of a
  free `className` or `style`.
- Prefer composition with `children` to a component with many boolean props.
- Do not define a component inside another component.
- Do not add `useMemo`, `useCallback` or `memo` by default. Add one if you measured a problem, and check first if the
  project uses React Compiler, which does most of it for you.
- Use the right HTML element first. Each control needs a name, and it must work with a keyboard.
- Show the loading, empty and error states. They are part of the feature.

## Tests

Test what a user sees and does. Find elements by role and name, not by class or test ID. Replace the network, not
your own modules.
