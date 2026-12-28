defmodule Bloodline.Workspace do
  @moduledoc false
  # Coordinate changes to discovery and staging with Bloodlet.Workspace.

  @app :bloodline
  @not_sources ["_build/", "deps/", "priv/bloodline/"]

  @doc """
  Returns `{workspace_relative_path, source_path}` pairs for the build inputs.
  """
  def sources(workspace) do
    sources(workspace, File.read!(Path.join(workspace, "workspace.blood")))
  end

  defp sources(workspace, text) do
    files =
      for path <- Path.wildcard(Path.join(workspace, "{workspace.blood,package.lock}")),
          do: {Path.basename(path), path}

    Enum.uniq(files ++ Enum.flat_map(members(text), &files(workspace, &1)))
  end

  # Mix dependencies may be outside the workspace, so we need the member globs
  # before Blood can load the staged workspace.
  defp members(text) do
    tokens =
      ~r/"(?:\\.|[^"\\])*"|\/\/[^\n]*|\w+|\S/s
      |> Regex.scan(text, capture: :first)
      |> Enum.map(&hd/1)
      |> Enum.reject(&String.starts_with?(&1, "//"))

    case Enum.chunk_by(tokens, &(&1 == "members")) do
      [_, ["members"], [":", "[" | rest]] -> member_list(rest, [])
      _ -> invalid_members!()
    end
  end

  defp member_list(["]" | _], acc), do: Enum.reverse(acc)

  defp member_list(["\"" <> string | rest], acc) do
    name = String.trim_trailing(string, "\"")

    if name == "" or String.contains?(name, "\\") or Path.type(name) != :relative or
         ".." in Path.split(name) do
      invalid_members!()
    end

    case rest do
      ["," | tail] -> member_list(tail, [name | acc])
      ["]" | _] -> Enum.reverse([name | acc])
      _ -> invalid_members!()
    end
  end

  defp member_list(_, _), do: invalid_members!()

  defp invalid_members! do
    raise ArgumentError,
          "workspace.blood must have a single members list. Use quoted relative paths without escapes or .. segments."
  end

  # Path dependencies, umbrella apps and libraries can share a deps directory outside the project.
  defp files(workspace, member) do
    with ["deps", name | rest] <- Path.split(member),
         {_app, root} <- Enum.find(Mix.Project.deps_paths(), &(to_string(elem(&1, 0)) == name)) do
      for {file, path} <- files_in(root, Path.join(["." | rest])),
          do: {Path.join(["deps", name, file]), path}
    else
      _ -> files_in(workspace, member)
    end
  end

  # Packages can have C sources and libraries with any extension, so this takes all files.
  defp files_in(root, member) do
    for path <- [root, member, "**"] |> Path.join() |> Path.wildcard(),
        File.regular?(path),
        name = Path.relative_to(path, root),
        # A member such as "." includes the whole project.
        not String.starts_with?(name, @not_sources) or String.starts_with?(member, "deps/"),
        do: {name, path}
  end

  def snapshot(workspace) do
    manifest = File.read!(Path.join(workspace, "workspace.blood"))

    files =
      for {name, path} <- sources(workspace, manifest) do
        {name, if(name == "workspace.blood", do: manifest, else: File.read!(path))}
      end

    digest = :crypto.hash(:sha256, :erlang.term_to_iovec(files)) |> Base.encode16(case: :lower)
    %{files: files, digest: digest}
  end

  def digest(workspace), do: snapshot(workspace).digest

  def copy!(workspace) when is_binary(workspace), do: copy!(snapshot(workspace))

  def copy!(%{files: _} = snapshot) do
    copy = Path.join([Mix.Project.app_path(), "#{@app}", "workspace"])
    File.mkdir_p!(copy)
    for name <- File.ls!(copy), name != ".blood", do: File.rm_rf!(Path.join(copy, name))
    write!(snapshot, copy)
  end

  def write!(snapshot, copy) do
    for {name, contents} <- snapshot.files do
      target = Path.join(copy, name)
      File.mkdir_p!(Path.dirname(target))
      File.write!(target, contents)
    end

    copy
  end

  @doc "Returns the path to the application's generated native files."
  def output_dir, do: Path.join([Mix.Project.app_path(), "priv", "#{@app}"])

  def make_output_dir! do
    priv = Path.dirname(output_dir())

    # If the project's priv directory is deleted, Mix leaves a broken link to it.
    if match?({:ok, _}, File.read_link(priv)) and not File.exists?(priv), do: File.rm!(priv)

    # Mix must link the project's priv before mkdir_p! makes a directory in its place.
    Mix.Project.build_structure()
    File.mkdir_p!(output_dir())
  end
end
