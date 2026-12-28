defmodule Bloodline.Protocol do
  @moduledoc false
  alias Bloodline.Error

  @protocol_version 1
  @max_frame_bytes 67_108_864
  @max_request_body_bytes @max_frame_bytes - 1_024
  # blood/bloodline/lib.blood has the same limit.
  @max_nesting 128

  @call 0
  @cast 1
  @reply 2
  @error 3
  @event 4
  @hello 5

  defguardp is_uint(n) when is_integer(n) and n >= 0

  def version, do: @protocol_version

  def call(id, body), do: [0x94, @call, Msgpax.pack!(id), body]
  def cast(body), do: [0x93, @cast, body]

  # Validate and encode in the caller. A malformed request would stop the program for every caller.
  def encode(method, params) when is_atom(method) or is_binary(method) do
    method = to_string(method)

    unless String.valid?(method) do
      raise ArgumentError, "Method names must be valid UTF-8 strings or atoms."
    end

    check!(params, 0)
    body = IO.iodata_to_binary([Msgpax.pack!(method), Msgpax.pack!(params)])

    if byte_size(body) > @max_request_body_bytes do
      raise ArgumentError,
            "encoded method and parameters exceed the limit of #{@max_request_body_bytes} bytes"
    end

    body
  end

  defp check!(value, _nesting) when is_binary(value) do
    if not String.valid?(value) do
      raise ArgumentError, "Invalid UTF-8 string. Use Bloodline.binary/1 to send raw bytes."
    end
  end

  defp check!(value, @max_nesting)
       when is_list(value) or (is_map(value) and not is_struct(value)) do
    raise ArgumentError, "lists and maps are nested more than #{@max_nesting} deep"
  end

  defp check!(value, nesting) when is_list(value), do: Enum.each(value, &check!(&1, nesting + 1))

  defp check!(value, nesting) when is_map(value) and not is_struct(value) do
    Enum.each(value, fn {key, item} ->
      check!(key, nesting + 1)
      check!(item, nesting + 1)
    end)
  end

  defp check!(value, _nesting) when is_struct(value, Msgpax.Bin), do: :ok

  defp check!(%_{} = value, _nesting) do
    raise ArgumentError,
          "Cannot encode a #{inspect(value.__struct__)} struct. " <>
            "Convert it to a map with Map.from_struct/1 or serialize it to bytes " <>
            "before calling Bloodline.binary/1."
  end

  defp check!(_value, _nesting), do: :ok

  def decode(frame) when byte_size(frame) > @max_frame_bytes, do: :invalid

  def decode(frame) do
    case Msgpax.unpack(frame) do
      {:ok, message} -> message(message)
      _ -> :invalid
    end
  end

  defp message([@reply, id, result]) when is_uint(id), do: {:reply, id, {:ok, result}}
  defp message([@hello, version]) when is_uint(version), do: {:hello, version}

  defp message([@error, id, code, message])
       when is_uint(id) and is_binary(code) and is_binary(message) do
    if String.valid?(code) and String.valid?(message),
      do: {:reply, id, {:error, %Error{code: code, message: message}}},
      else: :invalid
  end

  defp message([@event, name, payload]) when is_binary(name) do
    if String.valid?(name), do: {:event, name, payload}, else: :invalid
  end

  defp message(_), do: :invalid
end
