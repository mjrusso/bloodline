# Makes a PNG thumbnail of a PNG, JPEG, GIF or WebP image:
#
#     mix run examples/image/image.exs INPUT OUTPUT.png [WIDTH]

{input, output, width} =
  case System.argv() do
    [input, output] -> {input, output, 200}
    [input, output, width] -> {input, output, String.to_integer(width)}
  end

{:ok, images} = Bloodline.start_link({:bloodline, :image})
params = %{data: Bloodline.binary(File.read!(input)), width: width}

case Bloodline.call(images, :thumbnail, params, 30_000) do
  {:ok, png} ->
    File.write!(output, png)
    IO.puts("Wrote #{output} (#{byte_size(png)} bytes)")

  {:error, error} ->
    IO.puts("Failed: #{Exception.message(error)}")
end
