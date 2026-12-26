# TypeScript

Use when: the project has a `tsconfig.json` or `.ts` files.

## The architecture in this language

- A module is a folder with one `index.ts` that exports its public part. Other modules import only from there.
- The core is plain functions and types. It imports no framework, no SDK and no `process.env`.
- A port is a type in the core. For one operation, use a function type. For a few that belong together, use an
  object type. Do not write a class only to fill a port.
- Pass dependencies as arguments. Connect them in the entry file. Do not add a container for injection.

## Types

- Model states as a discriminated union, not as one type with many optional fields.
- Handle each case of a union, and let the compiler check it with `never` in the default branch.
- Give an ID or an amount a branded type if a mix-up would do harm.
- Data from outside is `unknown`. Parse it once at the edge with a schema, and derive the type from the schema.
- Do not use `any`, `!` or `as` to silence an error. `as const` and `satisfies` are fine.
- Prefer a union of strings to an `enum`. Avoid namespaces and parameter properties too, because a tool that only
  removes types cannot run them.
- Write the return type of each exported function.

## Errors

- Return an expected failure as a value in a union, so that the caller must handle it. Throw only for a bug or a
  failure that the caller cannot handle.
- Await each promise, or handle its rejection. Pass an `AbortSignal` to work that can be cancelled.

## Settings for a new project

`strict` is on by default from TypeScript 6. Also turn on `noUncheckedIndexedAccess`, `exactOptionalPropertyTypes`
and `erasableSyntaxOnly`, because `strict` does not include them. In an existing project, propose them as a
separate change.
