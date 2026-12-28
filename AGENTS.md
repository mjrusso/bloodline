# Bloodline Agent Instructions

These instructions apply throughout the Bloodline repository.

## What Bloodline is

Bloodline runs Blood programs from Elixir, each in its own operating system
process. `Bloodline.Terminal` controls the bundled Blood terminal emulator.
For Blood code that runs inside the BEAM, see [Bloodlet](https://github.com/mjrusso/bloodlet).

- A program's stdout carries only protocol frames. Write logs to stderr.
- The protocol is in `lib/bloodline/protocol.ex`, `blood/bloodline/lib.blood` and the
  README. Change all three together. If old programs can't understand the
  change, raise the protocol version on both sides and update the ready
  frames in `flake.nix` and `test/bloodline_test.exs`.
- `blood/terminal/values.blood` checks the names of keys, modifiers, mouse buttons
  and signals. `blood/terminal/main.blood` checks snapshot formats.
  `Bloodline.Terminal` raises `bad_argument` errors as `ArgumentError`.
- Keep workspace discovery, hashing and staging in `lib/bloodline/workspace.ex`
  consistent with `lib/bloodlet/workspace.ex` in `mjrusso/bloodlet`.
  Coordinate behavioral changes in both repositories. If the task covers only
  Bloodline, describe the companion change for Bloodlet separately.
- A change in any Blood package rebuilds every program the application
  compiles from that workspace. Blood packages can use one another without
  declaring dependencies, so relying on `deps` alone can leave executables
  out of date.
- Keep the sample programs in `examples/` out of the Hex package and
  generated API docs. They are not part of the supported API.
- There are two Blood workspaces, each with its own `package.lock`. Users build
  `blood/workspace.blood`. The one in the repository root also has the examples,
  which would make users fetch more packages.

## Working here

- Enter the development shell with `nix develop`, then run `just deps` on a
  fresh checkout.
- For prose-only changes, run `git diff --check`. Run `just docs` if the
  changes affect generated documentation.
- If you change runnable README examples, run `just test-readme`.
- For code, dependency or build changes, run `just ci` and fix every
  failure. `just --list` shows the separate steps.
- `just test-readme` runs the README examples and checks that the terminal
  and custom program work in a Mix release.
- If you change the README's Nix build recipe, run `just test-nix`.
- Blood is pre-alpha. `just update-blood` changes the pinned version everywhere
  and applies Blood's own migrations. Don't change the version by hand.
- Write a direct commit title. Include a body when the title and diff need
  additional context.
