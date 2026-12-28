defmodule Bloodline.Terminal.Decoder do
  @moduledoc false

  import Bitwise

  @attributes [
    bold: 1,
    dim: 2,
    italic: 4,
    blink: 16,
    reverse: 32,
    hidden: 64,
    strike: 128,
    overline: 512
  ]

  @underlines {nil, :single, :double, :curly, :dotted, :dashed}

  @doc "Decodes the reply to `screen`, which `screen_value` in values.blood encodes."
  def screen(%{
        "cols" => cols,
        "rows" => rows,
        "alternate" => alternate,
        "scrollback" => scrollback,
        "scroll_offset" => scroll_offset,
        "cursor" => cursor,
        "lines" => lines
      }) do
    %{
      cols: cols,
      rows: rows,
      alternate: alternate,
      scrollback: scrollback,
      scroll_offset: scroll_offset,
      cursor: decode_cursor(cursor),
      lines: Enum.map(lines, &decode_line/1)
    }
  end

  defp decode_cursor(nil), do: nil

  defp decode_cursor(%{"row" => row, "col" => col, "shape" => shape, "blink" => blink}) do
    %{
      row: row,
      col: col,
      shape: decode_shape(shape),
      blink: blink
    }
  end

  defp decode_shape("block"), do: :block
  defp decode_shape("underline"), do: :underline
  defp decode_shape("bar"), do: :bar

  defp decode_line([runs, backgrounds]) do
    %{
      runs: Enum.map(runs, &decode_run/1),
      backgrounds: Enum.map(backgrounds, &decode_background/1)
    }
  end

  defp decode_run([col, text, fg, bg, attributes, underline]) do
    %{
      col: col,
      text: text,
      fg: decode_color(fg),
      bg: decode_color(bg),
      attributes: for({name, bit} <- @attributes, (attributes &&& bit) != 0, do: name),
      underline: elem(@underlines, underline)
    }
  end

  defp decode_background([first, last, color]) do
    %{first: first, last: last, color: decode_color(color)}
  end

  defp decode_color([r, g, b]), do: {r, g, b}
  defp decode_color(color) when is_nil(color) or color in 0..255, do: color

  def event("changed", nil), do: :changed
  def event("output", data), do: {:output, data}

  def event("snapshot", [ref, contents]) do
    {:snapshot, :erlang.binary_to_term(ref, [:safe]), contents}
  end

  def event("bell", nil), do: :bell
  def event("title", title), do: {:title, title}
  def event("cwd", url), do: {:cwd, url}
  def event("reply", data), do: {:reply, data}
  def event("exit", %{"code" => code}), do: {:exit, {:code, code}}
  def event("exit", %{"signal" => signal}), do: {:exit, {:signal, signal}}
  def event("exit", _status), do: {:exit, :unknown}
  def event("notification", n), do: {:notification, n["title"], n["body"]}

  def event("program_status", %{"state" => state, "fields" => fields}) do
    status = %{
      state: decode_state(state),
      kind: nil,
      progress: nil,
      id: nil,
      app: nil,
      title: nil,
      msg: nil,
      extra: %{}
    }

    {:program_status, Enum.reduce(fields, status, &put_field/2)}
  end

  defp decode_state("idle"), do: :idle
  defp decode_state("working"), do: :working
  defp decode_state("done"), do: :done
  defp decode_state("blocked"), do: :blocked
  defp decode_state("error"), do: :error
  defp decode_state("clear"), do: :clear

  # The emulator only passes on fields that have valid values.
  defp put_field({"kind", "permission"}, status), do: %{status | kind: :permission}
  defp put_field({"kind", "question"}, status), do: %{status | kind: :question}
  defp put_field({"kind", "auth"}, status), do: %{status | kind: :auth}
  defp put_field({"progress", n}, status), do: %{status | progress: String.to_integer(n)}
  defp put_field({"id", id}, status), do: %{status | id: id}
  defp put_field({"app", app}, status), do: %{status | app: app}
  defp put_field({"title", title}, status), do: %{status | title: decode_base64(title)}
  defp put_field({"msg", msg}, status), do: %{status | msg: decode_base64(msg)}
  defp put_field({name, value}, status), do: put_in(status.extra[name], value)

  # The protocol allows leaving out the padding.
  defp decode_base64(value), do: Base.decode64!(value, padding: false)
end
