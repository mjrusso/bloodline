defmodule Mix.Tasks.Compile.Bloodline do
  @moduledoc """
  Builds Blood programs into `priv/bloodline` in the application's build directory.

  Add these entries to the list returned by `project/0` in `mix.exs` to build
  the [shout example](https://hexdocs.pm/bloodline/readme.html#your-first-blood-program).
  Here `:shout` names the executable and `"shout.main"` identifies its Blood entry point.

      compilers: Mix.compilers() ++ [:bloodline],
      bloodline: [programs: [shout: "shout.main"]]

  Create `workspace.blood` beside `mix.exs`. Include your packages and the
  Blood package that handles communication with Elixir.

      Workspace { members: ["blood/*", "deps/bloodline/blood/bloodline"] }

  Use one `members` list of comma-separated, double-quoted relative paths
  or globs. Absolute paths, `..` components and backslash escapes are
  unsupported. You can use `//` for line comments.

  If `workspace.blood` is in another directory, set `:workspace` to that
  directory, as in `bloodline: [workspace: "native", programs: ...]`.

  Run `blood pkg lock` after you change the dependencies of a Blood package.
  Commit `package.lock` so the compiler fetches the same versions on each build.

  If your project has a `priv` directory, Mix links to it from the build
  directory, so add `/priv/bloodline/` to `.gitignore`.

  The compiler runs `blood` from `PATH`, or the executable named by the
  `BLOODLINE_BLOOD` environment variable. `mix compile --force` rebuilds
  everything. Development and test builds are optimized too.
  """

  use Mix.Task.Compiler

  alias Bloodline.Workspace

  @recursive true

  @impl true
  def run(args) do
    programs = Keyword.get(config(), :programs, [])

    if programs == [] do
      clean()
      :noop
    else
      snapshot = Workspace.snapshot(workspace())
      manifest = :erlang.term_to_binary({programs, snapshot.digest})

      if "--force" not in args and built?(programs, manifest),
        do: :noop,
        else: build_all(programs, snapshot, manifest)
    end
  end

  @impl true
  def clean do
    File.rm_rf!(Workspace.output_dir())
    :ok
  end

  defp build_all(programs, snapshot, manifest) do
    executable = System.get_env("BLOODLINE_BLOOD", "blood")

    case System.find_executable(executable) do
      nil ->
        names = Enum.map_join(programs, ", ", &elem(&1, 0))

        message =
          "Mix couldn't find the Blood compiler #{inspect(executable)}. " <>
            "Check BLOODLINE_BLOOD and PATH. Skipped programs: #{names}. " <>
            "See https://hexdocs.pm/bloodline/readme.html#installation"

        clean()
        Mix.shell().error("warning: #{message}")
        {:ok, [diagnostic(:warning, message)]}

      blood ->
        copy = Workspace.copy!(snapshot)
        Workspace.make_output_dir!()

        stage =
          Workspace.output_dir() <> ".new-#{System.pid()}-#{System.unique_integer([:positive])}"

        File.mkdir!(stage)

        try do
          case fetch_and_build(&blood(blood, &1, copy), programs, stage) do
            [] ->
              File.write!(Path.join(stage, ".manifest"), manifest)
              publish!(stage)
              {:ok, []}

            logs ->
              {:error, Enum.map(logs, &diagnostic(:error, &1))}
          end
        after
          File.rm_rf!(stage)
        end
    end
  end

  defp publish!(stage) do
    live = Workspace.output_dir()
    backup = stage <> ".old"
    File.rename!(live, backup)

    try do
      File.rename!(stage, live)
    rescue
      error ->
        File.rename!(backup, live)
        reraise error, __STACKTRACE__
    end

    File.rm_rf!(backup)
  end

  defp fetch_and_build(blood, programs, stage) do
    case blood.(["pkg", "fetch"]) do
      # Simultaneous builds in one workspace cancel each other.
      :ok -> for program <- programs, {:error, log} <- [build(blood, program, stage)], do: log
      {:error, log} -> [log]
    end
  end

  defp build(blood, {name, entry}, stage) do
    Mix.shell().info("Building Blood program #{name}")
    blood.(["build", entry, "-o", Path.join(stage, to_string(name))])
  end

  defp blood(blood, args, dir) do
    case System.cmd(blood, args, cd: dir, stderr_to_stdout: true) do
      {_log, 0} ->
        :ok

      {log, _status} ->
        Mix.shell().error(log)
        {:error, log}
    end
  end

  defp diagnostic(severity, message) do
    %Mix.Task.Compiler.Diagnostic{
      compiler_name: "bloodline",
      file: Path.expand("workspace.blood", workspace()),
      message: message,
      position: 0,
      severity: severity
    }
  end

  defp built?(programs, manifest) do
    File.read(output(".manifest")) == {:ok, manifest} and
      Enum.all?(programs, fn {name, _entry} -> File.regular?(output(name)) end)
  end

  defp config, do: Mix.Project.config()[:bloodline] || []
  defp workspace, do: Keyword.get(config(), :workspace, ".")

  defp output(name), do: Path.join(Workspace.output_dir(), to_string(name))
end
