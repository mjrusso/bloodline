defmodule Bloodline.CompileTest do
  # These tests change Mix's shared project state and must run serially.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Mix.Tasks.Compile.Bloodline, as: Compiler

  # Writes the names of the files in the workspace to the output.
  @blood """
  #!/bin/sh
  [ "$1" = build ] || exit 0
  [ "$2" != b.main ] || ! grep -rq broken blood || { echo rejected; exit 1; }
  ls blood/a > "$4"
  """

  setup do
    dir = Path.join(System.tmp_dir!(), "bloodline-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "blood/a"))
    on_exit(fn -> File.rm_rf!(dir) end)

    File.write!(Path.join(dir, "workspace.blood"), ~s(Workspace { members: ["blood/*"] }))
    File.write!(Path.join(dir, "blood/a/main.blood"), "fine")
    blood = Path.join(dir, "blood.sh")
    File.write!(blood, @blood)
    File.chmod!(blood, 0o755)

    File.write!(Path.join(dir, "mix.exs"), """
    defmodule CompileTest#{System.unique_integer([:positive])}.MixProject do
      use Mix.Project
      def project, do: [app: :a, version: "0.1.0", bloodline: [programs: programs()]]
      defp programs do
        case File.read("mode") do
          {:ok, "none"} -> []
          {:ok, "one"} -> [a: "a.main"]
          _ -> [a: "a.main", b: "b.main"]
        end
      end
    end
    """)

    previous = System.get_env("BLOODLINE_BLOOD")
    System.put_env("BLOODLINE_BLOOD", blood)

    on_exit(fn ->
      if previous,
        do: System.put_env("BLOODLINE_BLOOD", previous),
        else: System.delete_env("BLOODLINE_BLOOD")
    end)

    %{dir: dir}
  end

  test "builds again after files are renamed, and after a failed build", %{dir: dir} do
    Mix.Project.in_project(:a, dir, fn _module ->
      assert {:ok, []} = compile()
      assert :noop = compile()

      File.rename!("blood/a/main.blood", "blood/a/other.blood")
      assert {:ok, []} = compile()
      assert File.read!(Path.join(Mix.Project.app_path(), "priv/bloodline/a")) == "other.blood\n"

      File.write!("blood/a/new.blood", "broken")
      assert {:error, [_]} = compile()
      assert {:error, [_]} = compile()

      for program <- ["a", "b"] do
        assert File.read!(Path.join(Bloodline.Workspace.output_dir(), program)) == "other.blood\n"
      end

      File.write!("blood/a/new.blood", "fine")
      assert {:ok, []} = compile()
    end)
  end

  test "removes obsolete programs, including the last one", %{dir: dir} do
    for {mode, expected} <- [{"both", ["a", "b"]}, {"one", ["a"]}, {"none", []}] do
      File.write!(Path.join(dir, "mode"), mode)

      Mix.Project.in_project(:a, dir, fn _ ->
        compile()

        assert Path.wildcard(Path.join(Bloodline.Workspace.output_dir(), "*"))
               |> Enum.map(&Path.basename/1)
               |> Enum.sort() == expected
      end)
    end
  end

  test "removes stale programs when the compiler is unavailable", %{dir: dir} do
    Mix.Project.in_project(:a, dir, fn _ ->
      assert {:ok, []} = compile()
      File.write!("blood/a/main.blood", "changed")
      missing = Path.join(dir, "missing")
      System.put_env("BLOODLINE_BLOOD", missing)
      assert {:ok, [%{severity: :warning, message: message}]} = compile()
      assert message =~ missing
      assert message =~ "BLOODLINE_BLOOD"
      refute File.exists?(Bloodline.Workspace.output_dir())
    end)
  end

  defp compile do
    {result, _output} =
      with_io(:stderr, fn ->
        {result, _output} = with_io(fn -> Compiler.run([]) end)
        result
      end)

    result
  end
end
