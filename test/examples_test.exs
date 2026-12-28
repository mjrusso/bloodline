defmodule Bloodline.ExamplesTest do
  use ExUnit.Case, async: true

  defp start(name), do: start_supervised!({Bloodline, {{:bloodline, name}, owner: self()}})

  @tag :tmp_dir
  test "watch reports changes", %{tmp_dir: dir} do
    watch = start(:watch)
    assert {:ok, _id} = Bloodline.call(watch, :watch, %{path: dir})
    file = Path.join(dir, "a.txt")
    File.write!(file, "a")
    assert_receive {:bloodline, ^watch, {"create", ^file}}, 2_000
    File.rm!(file)
    assert_receive {:bloodline, ^watch, {"delete", ^file}}, 2_000

    assert {:error, %{code: "watch_failed"}} =
             Bloodline.call(watch, :watch, %{path: Path.join(dir, "missing")})
  end

  test "image makes thumbnails and rejects bad data" do
    image = start(:image)
    params = %{data: Bloodline.binary(png(40, 20)), width: 10}
    assert {:ok, thumbnail} = Bloodline.call(image, :thumbnail, params)
    assert <<0x89, "PNG\r\n", 0x1A, "\n", _::64, 10::32, 5::32, _::binary>> = thumbnail

    assert {:error, %{code: "image_error"}} =
             Bloodline.call(image, :thumbnail, %{data: "not an image"})
  end

  @tag :tmp_dir
  test "grep sends matches before its reply", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "a.txt"), "one\ntwo\nthree\n")
    File.write!(Path.join(dir, "b.bin"), <<255, "two", 0>>)
    grep = start(:grep)
    assert Bloodline.call(grep, :search, %{pattern: "^t", path: dir}) == {:ok, 2}
    path = Path.join(dir, "a.txt")
    assert_received {:bloodline, _, {"match", %{"path" => ^path, "line" => 2, "text" => "two"}}}
    assert_received {:bloodline, _, {"match", %{"line" => 3, "text" => "three"}}}

    assert {:error, %{code: "bad_pattern"}} =
             Bloodline.call(grep, :search, %{pattern: "(", path: dir})
  end

  test "highlight splits code into tokens" do
    highlight = start(:highlight)
    params = %{language: "rs", code: "let x = \"é\"; // hi"}
    assert {:ok, [tokens]} = Bloodline.call(highlight, :highlight, params)
    assert ["keyword", "let"] in tokens
    assert Enum.map_join(tokens, &List.last/1) == params.code
  end

  defp png(width, height) do
    row = [0, List.duplicate(<<200, 100, 50>>, width)]

    [
      <<0x89, "PNG\r\n", 0x1A, "\n">>,
      chunk("IHDR", <<width::32, height::32, 8, 2, 0, 0, 0>>),
      chunk("IDAT", :zlib.compress(List.duplicate(row, height))),
      chunk("IEND", "")
    ]
  end

  defp chunk(type, data) do
    <<byte_size(data)::32, type::binary, data::binary, :erlang.crc32([type, data])::32>>
  end
end
