defmodule Bloodline.Error do
  @moduledoc "An error reply from a Blood program."

  @type t :: %__MODULE__{code: String.t(), message: String.t()}

  defexception [:code, :message]

  @impl true
  def message(%{code: code, message: message}), do: "#{code}: #{message}"
end
