defmodule BloodlineTest do
  use ExUnit.Case, async: true

  @echo {:bloodline, :echo}

  test "calls return replies" do
    echo = start_supervised!({Bloodline, @echo})
    params = %{"n" => -1, "list" => [1.5, nil, true, "日本"], "map" => %{"a" => 1}}
    assert Bloodline.call(echo, "echo", params) == {:ok, params}
  end

  test "bytes survive a round trip" do
    echo = start_supervised!({Bloodline, @echo})
    data = :crypto.strong_rand_bytes(5_000_000)
    assert Bloodline.call(echo, :echo, Bloodline.binary(data)) == {:ok, data}
  end

  test "large requests arrive" do
    echo = start_supervised!({Bloodline, @echo})

    for params <- [
          String.duplicate("a", 20_000_000),
          Bloodline.binary(:binary.copy(<<255>>, 60_000_000)),
          List.duplicate(1, 1_500_000)
        ] do
      assert {:ok, reply} = Bloodline.call(echo, :echo, params, 30_000)
      # The message replaces ExUnit's own, which would print megabytes.
      assert reply == if(is_struct(params), do: params.data, else: params), "wrong reply"
    end
  end

  test "requests nested more than 128 levels deep raise in the caller" do
    echo = start_supervised!({Bloodline, @echo})
    nested = fn depth -> Enum.reduce(1..depth, 1, fn _, inner -> [inner] end) end

    assert Bloodline.call(echo, :echo, nested.(128)) == {:ok, nested.(128)}
    assert_raise ArgumentError, ~r/128 deep/, fn -> Bloodline.call(echo, :echo, nested.(129)) end

    assert_raise ArgumentError, ~r/128 deep/, fn ->
      Bloodline.call(echo, :echo, %{a: nested.(128)})
    end
  end

  test "concurrent callers get their own replies" do
    echo = start_supervised!({Bloodline, @echo})

    1..500
    |> Task.async_stream(&{&1, Bloodline.call(echo, :echo, &1)}, max_concurrency: 50)
    |> Enum.each(fn {:ok, {n, reply}} -> assert reply == {:ok, n} end)
  end

  test "error replies are returned" do
    echo = start_supervised!({Bloodline, @echo})

    assert {:error, %Bloodline.Error{code: "unknown_method", message: "nope"}} =
             Bloodline.call(echo, :nope)
  end

  test "casts can cause events" do
    echo = start_supervised!({Bloodline, {@echo, owner: self()}})
    assert Bloodline.cast(echo, :notify, %{x: 1}) == :ok
    assert_receive {:bloodline, ^echo, {"notified", %{"x" => 1}}}
  end

  test "the first call comes before start_link returns" do
    {:ok, echo} = Bloodline.start_link(@echo, first_call: {:notify, 1})
    assert_received {:bloodline, ^echo, {"notified", 1}}
    assert Bloodline.call(echo, :echo, 2) == {:ok, 2}
    Bloodline.stop(echo)

    assert {:error, %Bloodline.Error{code: "unknown_method"}} =
             Bloodline.start_link(@echo, first_call: {:nope, nil})
  end

  test "a value that can't be encoded raises in the caller" do
    echo = start_supervised!({Bloodline, @echo})

    assert_raise ArgumentError, ~r/Method names must be valid UTF-8/, fn ->
      Bloodline.call(echo, <<255>>)
    end

    assert_raise ArgumentError, ~r/Method names must be valid UTF-8/, fn ->
      Bloodline.cast(echo, <<255>>)
    end

    assert_raise ArgumentError, fn -> Bloodline.call(echo, :echo, [%URI{}]) end
    assert_raise Protocol.UndefinedError, fn -> Bloodline.call(echo, :echo, self()) end

    assert_raise ArgumentError, ~r/Bloodline\.binary\/1/, fn ->
      Bloodline.call(echo, :echo, %{a: [<<255>>]})
    end

    assert_raise ArgumentError, fn -> Bloodline.cast(echo, :notify, %{<<255>> => 1}) end
    assert Bloodline.call(echo, :echo, 1) == {:ok, 1}
  end

  test "rejects malformed protocol fields" do
    for frame <- [[2, -1, nil], [3, 1, nil, "oops"], [4, 1, nil], [4, <<255>>, nil], [5, "1"]] do
      assert Bloodline.Protocol.decode(Msgpax.pack!(frame, iodata: false)) == :invalid
    end
  end

  @tag :capture_log
  @tag :tmp_dir
  test "an unsolicited reply stops the server with a protocol error", %{tmp_dir: dir} do
    Process.flag(:trap_exit, true)
    program = Path.join(dir, "unsolicited")

    File.write!(program, ~S"""
    #!/bin/sh
    printf '\000\000\000\003\222\005\001\000\000\000\004\223\002\001\300'
    """)

    File.chmod!(program, 0o755)
    {:ok, pid} = Bloodline.start_link(program)
    assert_receive {:EXIT, ^pid, :protocol_error}, 1000
  end

  @tag :capture_log
  test "a trap stops the server and exits the caller" do
    Process.flag(:trap_exit, true)
    {:ok, echo} = Bloodline.start_link(@echo)
    assert Bloodline.call(echo, :divide, %{a: 7, b: 2}) == {:ok, 3}

    assert {{:program_exited, status}, _} =
             catch_exit(Bloodline.call(echo, :divide, %{a: 1, b: 0}))

    assert status != 0
    assert_receive {:EXIT, ^echo, {:program_exited, ^status}}
  end

  test "the program exits when the server stops" do
    {:ok, echo} = Bloodline.start_link(@echo)
    {:os_pid, os_pid} = Port.info(:sys.get_state(echo).port, :os_pid)
    assert alive?(os_pid)
    Bloodline.stop(echo)
    assert exits?(os_pid, 100)
  end

  test "start_link reports missing executables and early program exits" do
    Process.flag(:trap_exit, true)
    assert {:error, {:program_not_found, _}} = Bloodline.start_link("/nonexistent")
    assert {:error, {:program_exited, 1}} = Bloodline.start_link(System.find_executable("false"))
  end

  @tag :tmp_dir
  test "events don't extend the start timeout", %{tmp_dir: dir} do
    Process.flag(:trap_exit, true)
    program = Path.join(dir, "events")

    # Sends the ready message, and then only events.
    File.write!(program, ~S"""
    #!/bin/sh
    printf '\000\000\000\003\222\005\001'
    while printf '\000\000\000\005\223\004\241x\300'; do sleep 0.01; done
    """)

    File.chmod!(program, 0o755)
    opts = [first_call: {:start, nil}, start_timeout: 200]
    assert Bloodline.start_link(program, opts) == {:error, :start_timeout}
  end

  test "start_link raises for unknown options" do
    assert_raise ArgumentError, fn -> Bloodline.start_link(@echo, ownr: self()) end
  end

  test "a supervised program drops events unless it has an owner" do
    assert %{start: {_, _, [_, [owner: nil]]}} = Bloodline.child_spec(@echo)
    assert %{start: {_, _, [_, [owner: :me]]}} = Bloodline.child_spec({@echo, owner: :me})
    echo = start_supervised!({Bloodline, @echo})
    :ok = Bloodline.cast(echo, :notify, 1)
    assert {:ok, 2} = Bloodline.call(echo, :echo, 2)
  end

  defp exits?(_os_pid, 0), do: false

  defp exits?(os_pid, tries) do
    if alive?(os_pid) do
      Process.sleep(10)
      exits?(os_pid, tries - 1)
    else
      true
    end
  end

  defp alive?(os_pid) do
    match?({_, 0}, System.cmd("kill", ["-0", "#{os_pid}"], stderr_to_stdout: true))
  end
end
