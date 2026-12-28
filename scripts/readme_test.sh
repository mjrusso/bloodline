#!/usr/bin/env bash
# Run the README examples against the Hex package built from this checkout.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

block() {
  awk -v section="$1" -v language="$2" -v n="$3" '
    /^[ ]*## / { sub(/^ +/, ""); active = ($0 == "## " section) }
    active && $1 == "```" language { indent = index($0, "`"); code = 1; count++; next }
    $1 == "```" { code = 0 }
    code && count == n { print substr($0, indent); found = 1 }
    END { if (!found) exit 1 }
  ' "${4:-$root/README.md}"
}

mkdir -p "$tmp/deps" "$tmp/blood/shout"
(cd "$root" && mix hex.build --unpack --output "$tmp/deps/bloodline")
test -s "$tmp/deps/bloodline/LICENSE"
test ! -e "$tmp/deps/bloodline/examples"
terminal_test=$(find "$tmp/deps/bloodline/blood/terminal" -name "*_tests.blood" -print -quit)
if [ -n "$terminal_test" ]; then
  echo "The Hex package includes terminal tests" >&2
  exit 1
fi
cp "$root/mix.lock" "$tmp"

cd "$tmp"
block "Your first Blood program" blood 1 > workspace.blood
block "Your first Blood program" blood 2 > blood/shout/package.blood
block "Your first Blood program" blood 3 > blood/shout/main.blood
cat > mix.exs <<'EXS'
defmodule MyApp.MixProject do
  use Mix.Project

  def project do
    [
      app: :my_app,
      version: "0.1.0",
      compilers: Mix.compilers() ++ [:bloodline],
      bloodline: [programs: [shout: "shout.main"]],
      deps: [{:bloodline, path: "deps/bloodline"}]
    ]
  end
end
EXS

mix deps.get
blood pkg lock
block "Your first Blood program" elixir 2 > shout.exs
mix run shout.exs

block "Calls, casts and events" elixir 1 > echo.exs
(cd "$root" && mix run "$tmp/echo.exs") | grep -Fx ready

block "Supervision and failures" elixir 1 > child.exs
mix run -e '
  {child, _} = Code.eval_file("child.exs")
  {:ok, sup} = Supervisor.start_link([child], strategy: :one_for_one)
  {:ok, "hello!"} = Bloodline.call(MyApp.Shout, :shout, %{text: "hello"})
  Supervisor.stop(sup)
'

block "Built-in terminal emulator" elixir 1 > hello.exs
terminal="$tmp/deps/bloodline/lib/bloodline/terminal.ex"
block "Running a shell" elixir 1 "$terminal" > shell.exs
block "Replaying output" elixir 1 "$terminal" > feed.exs
mix run hello.exs | grep -Fx hello
mix run -e '
  {html, _} = Code.eval_file("shell.exs")
  true = String.contains?(html, "mix.exs")
'
test "$(mix run feed.exs)" = $'hello\nhello world'
echo "The README examples work"

# Another project can depend on this one as a library, which then has no deps directory.
mkdir -p "$tmp/library" "$tmp/host"
cp -r blood workspace.blood package.lock "$tmp/library"
sed "s|\"deps/bloodline\"|\"$tmp/deps/bloodline\"|" mix.exs > "$tmp/library/mix.exs"
cat > "$tmp/host/mix.exs" <<'EXS'
defmodule Host.MixProject do
  use Mix.Project

  def project do
    [app: :host, version: "0.1.0", deps: [{:my_app, path: "../library"}]]
  end
end
EXS
cp mix.lock "$tmp/host"
(cd "$tmp/host" && mix deps.get && mix run -e '{:ok, shout} = Bloodline.start_link({:my_app, :shout}); {:ok, "hey!"} = Bloodline.call(shout, :shout, %{text: "hey"})')
echo "A library can have programs"

MIX_ENV=prod mix release --quiet
_build/prod/rel/my_app/bin/my_app eval '
  Code.eval_file("shout.exs")
  Code.eval_file("hello.exs")
' | grep -Fx hello
echo "The custom program and bundled terminal work in a release"
