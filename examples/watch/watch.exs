# Prints changes to the files in a directory:
#
#     mix run examples/watch/watch.exs [DIR]

defmodule Watch do
  def print(watcher, path) do
    receive do
      {:bloodline, ^watcher, {"overflow", nil}} -> IO.puts("some changes were missed")
      {:bloodline, ^watcher, {kind, file}} -> IO.puts("#{kind} #{Path.relative_to(file, path)}")
    end

    print(watcher, path)
  end
end

path = Path.expand(List.first(System.argv()) || ".")

{:ok, watcher} = Bloodline.start_link({:bloodline, :watch})
{:ok, _id} = Bloodline.call(watcher, :watch, %{path: path})
IO.puts("Watching #{path}. Press Ctrl+C twice to stop.")

Watch.print(watcher, path)
