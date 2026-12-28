defmodule Bloodline.WorkspaceTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  defp names(dir, members, files) do
    for file <- files do
      path = Path.join(dir, file)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, "")
    end

    File.write!(Path.join(dir, "workspace.blood"), "Workspace { members: #{inspect(members)} }")
    dir |> Bloodline.Workspace.sources() |> Enum.map(&elem(&1, 0)) |> Enum.sort()
  end

  test "sources are all the files of the members", %{tmp_dir: dir} do
    sources = [
      "blood/a/csrc/a.inc",
      "blood/a/lib.blood",
      "blood/a/vendor/lib/liba.a",
      "package.lock"
    ]

    assert names(dir, ["blood/*"], ["lib/a.ex", "deps/b/blood/b/lib.blood" | sources]) ==
             sources ++ ["workspace.blood"]

    assert "deps/b/blood/b/lib.blood" in names(dir, ["deps/b/blood/b"], [])
  end

  test "resolves dependencies outside the workspace through Mix", %{tmp_dir: dir} do
    # This workspace has no deps directory.
    assert "deps/credo/mix.exs" in names(dir, ["deps/credo"], [])
  end

  test "the digest changes with the names and contents of the sources", %{tmp_dir: dir} do
    names(dir, ["blood/*"], ["blood/a/lib.blood"])
    digest = Bloodline.Workspace.digest(dir)
    assert Bloodline.Workspace.digest(dir) == digest

    path = Path.join(dir, "blood/a/lib.blood")
    File.rename!(path, Path.join(dir, "blood/a/main.blood"))
    renamed = Bloodline.Workspace.digest(dir)
    assert renamed != digest

    File.write!(Path.join(dir, "blood/a/main.blood"), "changed")
    assert Bloodline.Workspace.digest(dir) not in [digest, renamed]
  end

  test "sources leave out what Mix builds", %{tmp_dir: dir} do
    built = ["_build/dev/a.blood", "deps/b/lib.blood", "priv/bloodline/a"]
    assert names(dir, ["."], ["lib.blood" | built]) == ["lib.blood", "workspace.blood"]
  end

  test "ignores commented members and stages exactly the hashed contents", %{tmp_dir: dir} do
    names(dir, ["a"], ["a/main.blood", "b/main.blood"])

    File.write!(Path.join(dir, "workspace.blood"), """
    // members: ["b"]
    Workspace { members: ["a", // "b"
    ] }
    """)

    snapshot = Bloodline.Workspace.snapshot(dir)
    File.write!(Path.join(dir, "a/main.blood"), "changed")
    copy = Bloodline.Workspace.write!(snapshot, Path.join(dir, "copy"))
    refute File.exists?(Path.join(copy, "b/main.blood"))
    assert Bloodline.Workspace.digest(copy) == snapshot.digest
    refute Bloodline.Workspace.digest(dir) == snapshot.digest
  end

  test "rejects unsupported member expressions", %{tmp_dir: dir} do
    for members <- [~s(["src", other]), ~s(["../outside"]), ~s(["src" "more"])] do
      File.write!(Path.join(dir, "workspace.blood"), "Workspace { members: #{members} }")
      assert_raise ArgumentError, fn -> Bloodline.Workspace.sources(dir) end
    end
  end
end
