# Searches the files in a directory, and prints matches as they are found:
#
#     mix run examples/grep/grep.exs PATTERN [DIR]

defmodule Grep do
  def print(grep, %Task{ref: ref} = search) do
    receive do
      {:bloodline, ^grep, {"match", %{"path" => file, "line" => line, "text" => text}}} ->
        IO.puts("#{file}:#{line}:#{text}")
        print(grep, search)

      # The program sends its reply after the last match, so nothing is left to print.
      {^ref, {:ok, count}} ->
        IO.puts("#{count} matching lines")

      {^ref, {:error, error}} ->
        IO.puts("Failed: #{Exception.message(error)}")
    end
  end
end

{pattern, path} =
  case System.argv() do
    [pattern] -> {pattern, "."}
    [pattern, path] -> {pattern, path}
  end

{:ok, grep} = Bloodline.start_link({:bloodline, :grep})
params = %{pattern: pattern, path: path}
Grep.print(grep, Task.async(fn -> Bloodline.call(grep, :search, params, :infinity) end))
