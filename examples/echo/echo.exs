# Shows calls, casts, events and errors:
#
#     mix run examples/echo/echo.exs

{:ok, echo} = Bloodline.start_link({:bloodline, :echo})

IO.inspect(Bloodline.call(echo, :echo, %{hello: "world"}), label: "call")
IO.inspect(Bloodline.call(echo, :divide, %{a: 7, b: 2}), label: "divide")
IO.inspect(Bloodline.call(echo, :unknown), label: "error")

Bloodline.cast(echo, :notify, %{n: 1})

receive do
  {:bloodline, ^echo, event} -> IO.inspect(event, label: "event")
end
