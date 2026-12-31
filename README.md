![Bloodline](site/assets/bloodline.png)

[![Hex][hex-badge]][hex] [![HexDocs][docs-badge]][docs]
[![BloodPkg](https://bloodpkg.org/badge/mjrusso/bloodline.svg)](https://bloodpkg.org/pkg/mjrusso/bloodline/)

# Bloodline

Bloodline lets you run [Blood](https://blood-lang.org) programs from Elixir. Mix compiles
them alongside your Elixir code. Each program runs in its own operating system process,
managed by an Elixir GenServer.

You can send requests to a Blood program, wait for replies and receive events.

For example, suppose you've written a Blood program called [`shout`](#your-first-blood-program)
that appends an exclamation mark to a message.

```elixir
{:ok, pid} = Bloodline.start_link({:my_app, :shout})
{:ok, "hello!"} = Bloodline.call(pid, :shout, %{text: "hello"})
:ok = Bloodline.stop(pid)
```

If a Blood program crashes, the Erlang virtual machine (the BEAM) keeps running.
An Elixir supervisor can restart the program. To call Blood functions directly inside
the BEAM, see [Bloodlet](https://github.com/mjrusso/bloodlet).

**Only run programs you trust.** Blood programs run with the same operating system
permissions as your Elixir application.

Bloodline also includes a [terminal emulator](#built-in-terminal-emulator) you can
use without writing any Blood code.

## Installation

Bloodline is tested on Linux and Macs with Apple silicon. You need Elixir 1.20 or later,
a C compiler and `blood` 0.0.25 on your `PATH`.

Blood is still in pre-alpha. To install the supported version, follow the
[Blood installation instructions](https://github.com/anomalyco/blood#get-started)
and run the commands below. If you use Nix, see
[Other installation options](#other-installation-options).

```sh
blood toolchain install 0.0.25
blood toolchain default 0.0.25
```

### Set up your Mix project

If you already have a Mix project, open the directory containing `mix.exs`.
To create a new project, use `--sup` so Mix generates the supervision tree used later.

```sh
mix new my_app --sup
cd my_app
```

Add [Bloodline](https://hex.pm/packages/bloodline) to the list returned by `deps/0` in `mix.exs`.

```elixir
{:bloodline, "~> 0.1.0"}
```

Fetch the dependencies from the project root.

```sh
mix deps.get
```

## Your first Blood program

In the [Mix project you set up above](#set-up-your-mix-project), build the `shout`
program from the introduction.

1. Add these entries to the keyword list returned by `project/0` in `mix.exs`.
   Mix builds the executable `shout` using the Blood function `shout.main` as its entry point.

   ```elixir
   compilers: Mix.compilers() ++ [:bloodline],
   bloodline: [programs: [shout: "shout.main"]]
   ```

2. Create `workspace.blood` beside `mix.exs`. The workspace includes your packages
   under `blood/` and Bloodline's request-handling package under `deps/`.

   ```blood
   Workspace { members: ["blood/*", "deps/bloodline/blood/bloodline"] }
   ```

3. Create the directory `blood/shout` and save this file as `blood/shout/package.blood`.

   ```blood
   Package {
       name: "shout"
       entry: "shout.main"
       deps: [
           Dep { name: "bloodline", caps: [.Stdio] },
           Dep { name: "msgpack", source: .Blood },
       ]
   }
   ```

4. Save the request loop as `blood/shout/main.blood`.

   ```blood
   namespace shout

   pub fn main() fails { bloodline.Error } {
       provide { std.sys.Host } {
           let conn = bloodline.Conn.open()?
           while conn.recv()? is .Some(req) {
               let text = bloodline.text(req.params, "text") ?? ""
               conn.reply(req, .Str("$text!"))?
           }
       }
   }
   ```

5. Run `blood pkg lock` in the project root. Commit the generated `package.lock` and
   repeat this step whenever you change a Blood package's dependencies.

6. Start `iex -S mix`. Mix builds the program. If your application has a different name,
   replace `:my_app` with the `:app` value from `project/0` in `mix.exs`.

   ```elixir
   {:ok, pid} = Bloodline.start_link({:my_app, :shout})
   {:ok, "hello!"} = Bloodline.call(pid, :shout, %{text: "hello"})
   :ok = Bloodline.stop(pid)
   ```

In `start_link/1`, `:shout` selects the executable from step 1. In `call/3`, `:shout` becomes the
string `"shout"` in `req.method`. The loop ignores the method name and appends `!` to every request's
text. The [echo example](https://github.com/mjrusso/bloodline/tree/main/examples/echo)
shows how to dispatch requests by name.

Bloodline encodes the key `:text` as `"text"`, so `bloodline.text(req.params, "text")` reads
its value. If the key is missing or its value isn't a string, `?? ""` supplies an empty string
and the program replies with `"!"`.

Avoid using both `:text` and `"text"` in the same map. They encode to the same key, so one
value can be lost.

Reserve stdout for protocol messages and write logs to stderr. When Elixir closes the port,
`recv` returns `.None` and the program must exit.

## Calls, casts and events

A **call** waits for a reply. A **cast** returns `:ok` without waiting for the program
to process the request. The program can send **events** at any time, even while a call
is in progress.

The [echo example](https://github.com/mjrusso/bloodline/tree/main/examples/echo)
replies to `:echo` with the data it received and sends a `"notified"` event for
`:notify`. To try it, start `iex -S mix` in the [Bloodline checkout](#examples).
The Hex package doesn't include the examples.

```elixir
{:ok, pid} = Bloodline.start_link({:bloodline, :echo})
{:ok, "hello"} = Bloodline.call(pid, :echo, "hello")
:ok = Bloodline.cast(pid, :notify, "ready")

receive do
  {:bloodline, ^pid, {"notified", message}} -> IO.puts(message)
end

:ok = Bloodline.stop(pid)
```

This prints `ready`. By default, events go to the process that called
`Bloodline.start_link/1`. To send them to another process, pass `owner: recipient_pid`
to `Bloodline.start_link/2`. See [Bloodline](https://hexdocs.pm/bloodline/Bloodline.html)
for message formats and timeouts.

## Supervision and failures

If the Blood program exits, its GenServer stops. The exit signal can also terminate
the process that started it. To restart `shout` automatically, add this entry to the
`children` list in `lib/my_app/application.ex` in the project you created with `--sup`.

```elixir
{Bloodline, {{:my_app, :shout}, name: MyApp.Shout}}
```

Restart `iex -S mix` in `my_app` and call the program by its registered name, for example
`Bloodline.call(MyApp.Shout, :shout, %{text: "hello"})`. For a supervised program
that sends events, set `:owner` explicitly or the events are dropped.

If the program rejects a request, `Bloodline.call/3` returns `{:error, %Bloodline.Error{}}`.
The program can keep running. If a call times out, the caller exits and the program
can still finish the request.

## Built-in terminal emulator

Mix builds the terminal emulator when it compiles Bloodline. After
[installation](#installation), run `iex -S mix` in your project.
You can skip the workspace and compiler setup for custom programs.

Paste this example into IEx. It runs `echo`, waits for the command to finish and prints `hello`.

```elixir
alias Bloodline.Terminal

{:ok, term} = Terminal.start_link(command: "echo", args: ["hello"])

receive do
  {:bloodline, ^term, {:exit, _status}} ->
    IO.puts(String.trim_trailing(Terminal.snapshot(term)))
end

Terminal.stop(term)
```

You can read the final screen until you call `Terminal.stop/1`. See
[Bloodline.Terminal](https://hexdocs.pm/bloodline/Bloodline.Terminal.html)
for examples of sending keystrokes, capturing HTML and replaying recorded output.

## Examples

These are samples to copy from, not part of the API. To run them, clone this repository, then
run `nix develop` and `just deps`.

| Example | What you can do |
| --- | --- |
| [echo](https://github.com/mjrusso/bloodline/tree/main/examples/echo) | send a message and handle replies, events and errors |
| [watch](https://github.com/mjrusso/bloodline/tree/main/examples/watch) | watch files for changes while answering requests |
| [image](https://github.com/mjrusso/bloodline/tree/main/examples/image) | send an image as binary data and get a thumbnail back |
| [grep](https://github.com/mjrusso/bloodline/tree/main/examples/grep) | search files and receive matches as events |
| [highlight](https://github.com/mjrusso/bloodline/tree/main/examples/highlight) | highlight source code and return nested data |

```sh
mix run examples/grep/grep.exs 'def \w+' lib
```

## Project configuration

### Other installation options

**Local checkout.** If you have a `bloodline/` checkout beside `my_app/`, you can
replace the Hex dependency with the following entry.

```elixir
{:bloodline, git: Path.expand("../bloodline", __DIR__)}
```

When you run `mix deps.get`, Mix copies the committed files into
`deps/bloodline/`, where `blood pkg lock` can find them. Run `mix deps.update bloodline`
to pick up new commits.

**Nix.** On Linux (x86-64 or ARM64) and Macs with Apple silicon, you can get the
required Blood version from Bloodline's flake.

```sh
nix shell github:mjrusso/bloodline/v0.1.0#blood
```

From a local checkout, run `nix shell .#blood` in the repository root.

In your own flake, add `github:mjrusso/bloodline/v0.1.0`
as the `bloodline` input and `bloodline.packages.${system}.blood` to your development
shell's `packages` list.

### Workspaces and builds

- Use one `members` list of quoted paths relative to the workspace. Globs such as `"blood/*"`
  are supported. Mix rejects absolute paths, `..` components and backslash escapes.
  Changing a file in any member rebuilds all programs in the application. List only package
  directories to avoid rebuilding on unrelated changes. Bloodline skips `_build/`,
  `priv/bloodline/` and `deps/` when scanning `"."`. List dependencies explicitly as in
  the [shout example](#your-first-blood-program).
- `mix compile` puts the programs in `priv/bloodline/` in the build directory. If your project
  has a `priv` directory, Mix creates a symlink from the build directory to your project's
  `priv` directory. Add `/priv/bloodline/` to `.gitignore` to keep the executables out of Git.
- In an umbrella project, put `blood`, `workspace.blood` and `package.lock` at the root, and add
  `workspace: "../.."` to `:bloodline` in the application's `mix.exs`.

### Publishing a library

To publish a library that includes Blood programs, add `blood`, `workspace.blood` and
`package.lock` to `:files` in the package settings in `mix.exs`. Anyone building the library
from source needs Blood and a C compiler.

## Troubleshooting

In `{:program_not_found, path}`, the path identifies the missing executable.
For your own programs, check that the application and executable names in
`Bloodline.start_link/2` match those in `mix.exs`.

Check `blood --version` in the shell where you run Mix. If you've set `BLOODLINE_BLOOD`, Mix
uses that executable. Run `"$BLOODLINE_BLOOD" --version` to check it or unset the variable
to use `blood` from `PATH`.

If Mix can't find Blood during a rebuild, it warns, removes stale executables and continues.
If compilation itself fails, the previous successful build stays in place.

After installing Blood, run `mix deps.compile bloodline --force` to rebuild the bundled terminal.
Run `mix compile --force` in your project to rebuild your own programs.

## Building with Nix

`mix compile` downloads Blood packages, which a sandboxed build can't do. The flake provides them as
`blood-deps`. Add the following settings to the derivation that runs `mix compile` or `mix release`.

```nix
nativeBuildInputs = [ bloodline.packages.${system}.blood ];
BLOOD_OFFLINE = "1";
BLOOD_TOOLCHAIN = "local";
preConfigure = ''
  export HOME=$TMPDIR BLOOD_PKG_CACHE=$TMPDIR/blood-deps
  cp -r ${bloodline.packages.${system}.blood-deps} $BLOOD_PKG_CACHE
  chmod -R u+w $BLOOD_PKG_CACHE
'';
```

`blood-deps` contains only the packages that the terminal program uses. If your own programs need
others, build a set from your `package.lock` with
[blood-nix](https://github.com/grisetio/blood-nix).

## Protocol

On stdin and stdout, each frame starts with a four-byte big-endian length followed by a
[MessagePack](https://msgpack.org) array. The length counts the bytes in the encoded array,
up to 64 MiB. Bloodline reserves 1 KiB of that limit for request headers, leaving 64 MiB
minus 1 KiB for the encoded method and parameters together.

Lists and maps in `params` can be nested up to 128 levels deep. Methods, event names, error
codes and error messages are UTF-8 strings. Request IDs are non-negative integers.
Convert Elixir structs to maps before sending them, and wrap arbitrary bytes in `Bloodline.binary/1`.

| Direction | Message | Meaning |
| --- | --- | --- |
| to the program | `[0, id, method, params]` | call |
| to the program | `[1, method, params]` | cast |
| to Elixir | `[2, id, result]` | reply |
| to Elixir | `[3, id, code, message]` | error reply |
| to Elixir | `[4, name, payload]` | event |
| to Elixir | `[5, 1]` | ready, with the protocol version; sent once, before anything else |

## Development

```sh
nix develop
just deps
just ci
```

`just update-blood` selects the latest Blood release packaged by
[blood-nix](https://github.com/grisetio/blood-nix) and runs Blood's migrations.
A GitHub Actions workflow runs it daily and opens a pull request for each new version.
If the checks fail after migration, review the API changes linked from the pull request
and update the affected calls.

To publish a new version, follow the
[release steps](https://github.com/mjrusso/bloodline/blob/main/RELEASING.md).

## License

Bloodline is licensed under the [Apache License 2.0](LICENSE).

Copyright (c) 2026, [Michael Russo](https://mjrusso.com).

[hex-badge]: https://img.shields.io/hexpm/v/bloodline.svg
[hex]: https://hex.pm/packages/bloodline
[docs-badge]: https://img.shields.io/badge/HexDocs-docs-blue.svg
[docs]: https://hexdocs.pm/bloodline
