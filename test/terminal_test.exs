defmodule Bloodline.TerminalTest do
  use ExUnit.Case, async: true

  alias Bloodline.Terminal

  defp sh(script, opts \\ []), do: start([command: "sh", args: ["-c", script]] ++ opts)

  defp start(opts), do: start_supervised!({Terminal, [owner: self()] ++ opts})

  defp await_exit(term) do
    assert_receive {:bloodline, ^term, {:exit, status}}, 5_000
    status
  end

  defp await_text(term, text) do
    plain = Terminal.snapshot(term)

    if plain =~ text do
      plain
    else
      assert_receive {:bloodline, ^term, :changed}, 5_000
      await_text(term, text)
    end
  end

  describe "with a command" do
    test "runs it on a PTY and reports its exit code" do
      term = sh("test -t 0 && test -t 1 && echo tty; exit 3")
      assert await_exit(term) == {:code, 3}
      assert "tty" <> _ = Terminal.snapshot(term)
    end

    test "processes all output before the exit" do
      for n <- 1..20 do
        {:ok, term} = Terminal.start_link(command: "sh", args: ["-c", "seq 5000; echo end#{n}"])
        assert await_exit(term) == {:code, 0}
        text = Terminal.snapshot(term)
        assert text =~ "end#{n}"
        Terminal.stop(term)
      end
    end

    test "sends input, keys and pastes" do
      term = start(command: "cat")
      :ok = Terminal.write(term, "typed\n")
      await_text(term, ~r/typed\s+typed/)
      :ok = Terminal.key(term, "k")
      :ok = Terminal.key(term, "é")
      :ok = Terminal.key(term, :enter)
      await_text(term, ~r/ké\s+ké/)
      :ok = Terminal.paste(term, "pasted")
      :ok = Terminal.key(term, :enter)
      await_text(term, ~r/pasted\s+pasted/)
      :ok = Terminal.key(term, "d", [:ctrl])
      assert await_exit(term) == {:code, 0}
      assert {:error, :not_running} = Terminal.write(term, "late")
    end

    test "raises for arguments that don't exist" do
      term = start(command: "cat")
      assert_raise ArgumentError, "unknown key: nope", fn -> Terminal.key(term, :nope) end

      for call <- [
            fn -> Terminal.key(term, "c", [:control]) end,
            fn -> Terminal.mouse(term, button: :fourth) end,
            fn -> Terminal.mouse(term, action: :drag) end,
            fn -> Terminal.signal(term, :stop) end,
            fn -> Terminal.mouse(term, column: 1) end,
            fn -> Terminal.mouse(term, col: -1) end,
            fn -> Terminal.snapshot(term, scrollback: -1) end,
            fn -> Terminal.snapshot(term, format: :text) end,
            fn -> Terminal.request_snapshot(term, lines: 1) end,
            fn -> Terminal.request_snapshot(term, format: :text) end,
            fn -> Terminal.start_link(comand: "cat") end,
            fn -> Terminal.start_link(command: "echo", args: [1]) end,
            fn -> Terminal.start_link(command: "env", env: %{"PORT" => 4000}) end,
            fn -> Terminal.start_link(cols: 0) end,
            fn -> Terminal.start_link(scrollback: nil) end,
            fn -> Terminal.start_link(output: 1) end,
            fn -> Terminal.resize(term, 80, 65_536) end
          ] do
        assert_raise ArgumentError, call
      end

      assert Terminal.write(term, "still running") == :ok
    end

    test "reports mouse events to a command that asked for them" do
      term = sh("stty raw -echo; printf '\\033[?1000h\\033[?1006hready'; head -c 9 | od -An -c")
      await_text(term, "ready")
      :ok = Terminal.mouse(term, button: :left, col: 4, row: 2)
      await_exit(term)
      assert Terminal.snapshot(term) =~ ~r/\[\s+<\s+0\s+;\s+5\s+;\s+3\s+M/
    end

    test "answers queries from the command" do
      term = sh("stty raw -echo; printf '\\033[6n'; dd bs=1 count=6 2>/dev/null | od -An -c")
      await_exit(term)
      text = Terminal.snapshot(term)
      assert text =~ ~r/033\s+\[\s+1\s+;\s+1\s+R/
    end

    test "sets the size, directory and environment" do
      term =
        sh("stty size; pwd; echo [$A] [$HOME]",
          cols: 100,
          rows: 30,
          cd: "/",
          env: %{"A" => "1", "HOME" => nil}
        )

      await_exit(term)
      text = Terminal.snapshot(term)
      assert ["30 100", "/", "[1] []" | _] = String.split(text, "\n")
    end

    test "applies terminal defaults only to omitted variables" do
      for {env, expected} <- [
            {%{}, ["COLORTERM=truecolor", "TERM=xterm-256color"]},
            {%{"TERM" => nil, "COLORTERM" => nil}, []},
            {%{"TERM" => "vt100", "COLORTERM" => nil}, ["TERM=vt100"]}
          ] do
        term = start(command: "env", env: env, output: true)
        assert await_exit(term) == {:code, 0}

        variables =
          events(term)
          |> output()
          |> String.split("\r\n")
          |> Enum.filter(&String.starts_with?(&1, ["TERM=", "COLORTERM="]))

        assert Enum.sort(variables) == expected
        stop_supervised!(Terminal)
      end
    end

    test "resizes the PTY" do
      term = sh("trap 'stty size; exit' WINCH; echo ready; while :; do sleep 0.05; done")
      await_text(term, "ready")
      :ok = Terminal.resize(term, 50, 10)
      await_exit(term)
      text = Terminal.snapshot(term)
      assert text =~ "10 50"
    end

    test "signals the command" do
      term = start(command: "sleep", args: ["60"])
      :ok = Terminal.signal(term, :term)
      assert await_exit(term) == {:signal, 15}
    end

    test "reports the exit when a background process keeps printing" do
      term = sh("trap '' HUP; (while :; do echo x; done) & sleep 0.1; exit 5")
      assert await_exit(term) == {:code, 5}
    end

    test "reports the exit when a background process keeps the PTY open" do
      term = sh("trap '' HUP; sleep 3 & echo started; exit 4")
      assert await_exit(term) == {:code, 4}
      assert "started" <> _ = Terminal.snapshot(term)
    end

    test "stays responsive while the command floods it" do
      term = start(command: "yes")
      await_text(term, "y")
      for _ <- 1..50, do: assert(is_binary(Terminal.snapshot(term)))
      :ok = Terminal.key(term, "c", [:ctrl])
      assert await_exit(term) == {:signal, 2}
    end

    test "delivers large input intact" do
      term = sh("stty raw -echo; echo ready; head -c 3000000 | sha256sum")
      await_text(term, "ready")
      data = Base.encode64(:crypto.strong_rand_bytes(2_250_000))
      for <<part::binary-size(500_000) <- data>>, do: :ok = Terminal.write(term, part)
      assert await_exit(term) == {:code, 0}
      text = Terminal.snapshot(term)
      assert text =~ Base.encode16(:crypto.hash(:sha256, data), case: :lower)
    end

    test "refuses input that the command doesn't read" do
      term = sh("stty raw; echo ready; sleep 60")
      await_text(term, "ready")
      chunk = String.duplicate("x", 1_000_000)
      results = for _ <- 1..6, do: Terminal.write(term, chunk)
      assert :ok = hd(results)
      assert {:error, :input_full} = List.last(results)
      assert is_binary(Terminal.snapshot(term))
    end

    test "kills the command when the terminal stops" do
      term = sh("trap '' HUP TERM; echo pid=$$; while :; do sleep 0.1; done")
      [_, os_pid] = Regex.run(~r/pid=(\d+)/, await_text(term, ~r/pid=\d+\s/))
      stop_supervised!(Terminal)

      eventually(fn ->
        match?({_, 1}, System.cmd("kill", ["-0", os_pid], stderr_to_stdout: true))
      end)
    end

    test "returns an error when the command doesn't exist" do
      assert {:error, {:spawn_failed, _message}} =
               Terminal.start_link(command: "no-such-command")
    end
  end

  test "a supervised terminal sends events to its named owner and can be restarted" do
    Process.register(self(), __MODULE__.Owner)
    name = __MODULE__.Terminal
    opts = [name: name, owner: __MODULE__.Owner, command: "sh", args: ["-c", "read -r _"]]
    children = [{Terminal, opts}]

    start_supervised!(%{
      id: :sup,
      start: {Supervisor, :start_link, [children, [strategy: :one_for_one]]}
    })

    first = Process.whereis(name)
    :ok = Terminal.write(name, "\n")
    assert await_exit(first) == {:code, 0}
    assert Process.whereis(name) == first

    :ok = Terminal.stop(name)

    second =
      eventually(fn ->
        pid = Process.whereis(name)
        pid != first && pid
      end)

    :ok = Terminal.write(second, "\n")
    assert await_exit(second) == {:code, 0}
  end

  describe "output events" do
    test "preserve the bytes read from the PTY" do
      term =
        sh("stty -echo; printf 'a\\033[31mred\\033[0m\\n\\033[6n'; printf 'é\\007end'",
          output: true
        )

      assert await_exit(term) == {:code, 0}
      assert output(events(term)) == "a\e[31mred\e[0m\r\n\e[6né\aend"
    end

    test "are off by default" do
      term = sh("echo hi")
      await_exit(term)
      refute Enum.any?(events(term), &match?({:output, _}, &1))
    end

    test "come before the events they cause, in the order written" do
      report = &"printf '\\033]7501;state=#{&1}\\033\\\\'"
      script = "printf one; #{report.("working")}; read -r _; printf two; #{report.("done")}"
      term = sh(script, output: true)
      first = output_until_status(term, :working)
      assert first =~ "one" and first =~ "working"
      :ok = Terminal.write(term, "\n")
      second = output_until_status(term, :done)
      assert second =~ "two" and second =~ "done"
      await_exit(term)
    end

    test "preserve incomplete escape sequences and UTF-8 characters across snapshots" do
      for part <- [
            "\e[3\b",
            "\e",
            "\e[3",
            "\e]2;ti",
            "\eP1$r0",
            "\eP1$r0\e",
            "\e_Gx",
            <<0xE6, 0x97>>
          ] do
        rest =
          case part do
            "\e" -> "[31mx"
            "\e[3\b" -> "1mx"
            "\e[3" -> "1mx"
            "\e]2;ti" -> "tle\ax"
            "\eP1$r0" -> "m\e\\x"
            "\eP1$r0\e" -> "\\x"
            "\e_Gx" -> "y\e\\x"
            <<0xE6, 0x97>> -> <<0xA5>>
          end

        first = start_supervised!({Terminal, cols: 20, rows: 3}, id: :first)
        :ok = Terminal.feed(first, "\e[1mab" <> part)
        contents = Terminal.snapshot(first, format: :vt)
        assert_same_screen(first, [contents, rest], [rest], cols: 20, rows: 3)
        stop_supervised!(:first)
      end
    end

    @tag :tmp_dir
    test "reproduce the live screen when replayed after a requested snapshot", %{tmp_dir: dir} do
      :rand.seed(:exsss, {1, 2, 3})
      written = for _ <- 1..60_000, into: "", do: random_output()
      path = Path.join(dir, "output")
      File.write!(path, written)

      size = [cols: 60, rows: 20]
      term = sh("stty raw -echo; cat '#{path}'", [output: true] ++ size)

      refs =
        for _ <- 1..40 do
          Process.sleep(1)
          Terminal.request_snapshot(term, format: :vt)
        end

      await_exit(term)
      last = Terminal.request_snapshot(term)
      assert_receive {:bloodline, ^term, {:snapshot, ^last, _}}, 5_000
      events = events(term)
      assert output(events) == written

      for ref <- refs do
        [{:snapshot, ^ref, contents} | later] =
          Enum.drop_while(events, &(not match?({:snapshot, ^ref, _}, &1)))

        assert_same_screen(term, [contents, output(later)], [], size)
      end
    end
  end

  describe "os_pid/1" do
    test "returns the command's pid until it exits" do
      term = sh("echo pid=$$; read -r _")
      [_, pid] = Regex.run(~r/pid=(\d+)/, await_text(term, ~r/pid=\d+\s/))
      assert Terminal.os_pid(term) == String.to_integer(pid)
      :ok = Terminal.key(term, :enter)
      await_exit(term)
      assert Terminal.os_pid(term) == nil
    end

    test "returns nil without a command" do
      assert Terminal.os_pid(start([])) == nil
    end
  end

  test "a snapshot that is too large raises, and the terminal keeps working" do
    term = start(cols: 200, rows: 24)
    cell = for n <- 1..200, into: "", do: "\e[38;2;#{n};0;0mx"
    for _ <- 1..10, do: Terminal.feed(term, List.duplicate([cell, "\r\n"], 1_000))

    for snapshot <- [&Terminal.snapshot/2, &Terminal.request_snapshot/2] do
      assert_raise Bloodline.Error, ~r/^too_large/, fn ->
        snapshot.(term, format: :html, scrollback: 10_000)
      end
    end

    assert Terminal.snapshot(term) =~ "xxx"
  end

  @tag :tmp_dir
  test "stopping while the command prints is quiet", %{tmp_dir: dir} do
    program = Path.join(dir, "terminal")
    path = Application.app_dir(:bloodline, "priv/bloodline/terminal")
    File.write!(program, "#!/bin/sh\n'#{path}' 2>>'#{dir}/stderr'\necho x >>'#{dir}/done'\n")
    File.chmod!(program, 0o755)

    for _ <- 1..20 do
      {:ok, term} = Bloodline.start_link(program)

      {:ok, nil} =
        Bloodline.call(term, :start, %{
          command: "yes",
          args: [],
          cd: nil,
          env: %{},
          cols: 80,
          rows: 24,
          scrollback: 0,
          output: true
        })

      assert_receive {:bloodline, ^term, {"output", _}}, 5_000
      Bloodline.stop(term)
    end

    eventually(fn -> match?({:ok, %{size: 40}}, File.stat("#{dir}/done")) end)
    assert File.read!(Path.join(dir, "stderr")) == ""
  end

  defp eventually(check, tries \\ 500)
  defp eventually(_check, 0), do: flunk("condition did not become true within 5 seconds")

  defp eventually(check, tries) do
    check.() ||
      (
        Process.sleep(10)
        eventually(check, tries - 1)
      )
  end

  defp output_until_status(term, state, seen \\ "") do
    receive do
      {:bloodline, ^term, {:output, data}} -> output_until_status(term, state, seen <> data)
      {:bloodline, ^term, {:program_status, %{state: ^state}}} -> seen
    after
      5_000 -> flunk("missing #{state} status")
    end
  end

  defp events(term) do
    receive do
      {:bloodline, ^term, event} -> [event | events(term)]
    after
      0 -> []
    end
  end

  defp output(events), do: for({:output, data} <- events, into: "", do: data)

  # Check that replaying the snapshot and subsequent output reproduces the live screen.
  defp assert_same_screen(term, replay, rest, size) do
    for data <- rest, do: :ok = Terminal.feed(term, data)
    viewer = start_supervised!({Terminal, size}, id: :viewer)
    :ok = Terminal.feed(viewer, replay)
    assert Terminal.snapshot(viewer, format: :vt) == Terminal.snapshot(term, format: :vt)
    stop_supervised!(:viewer)
  end

  defp random_output do
    Enum.random([
      "\e[#{:rand.uniform(7) + 30}m",
      "\e[38;2;#{:rand.uniform(255)};0;9;1m",
      "\e[0m",
      "\r\n",
      "\e[#{:rand.uniform(20)};#{:rand.uniform(60)}H",
      "\e]2;title\a",
      "\eP$qm\e\\",
      "日本",
      "é🙂",
      "word "
    ])
  end

  describe "without a command" do
    test "formats snapshots" do
      term = start(cols: 20, rows: 3)
      :ok = Terminal.feed(term, "hello \e[1;32mworld\e[0m")
      assert "hello world" <> _ = Terminal.snapshot(term)
      html = Terminal.snapshot(term, format: :html)
      assert html =~ ~r/<span style="[^"]*bold[^"]*">world/

      vt = Terminal.snapshot(term, format: :vt)
      copy = start_supervised!({Terminal, cols: 20, rows: 3}, id: :copy)
      :ok = Terminal.feed(copy, vt)
      assert Terminal.snapshot(copy, format: :html) == html
    end

    test "rejects incomplete screen rows and missing fields" do
      screen = %{
        "cols" => 10,
        "rows" => 1,
        "alternate" => false,
        "scrollback" => 0,
        "scroll_offset" => 0,
        "cursor" => nil,
        "lines" => []
      }

      for invalid <- [
            Map.delete(screen, "cols"),
            %{screen | "lines" => [[[[1]], []]]},
            %{screen | "lines" => [[[], [[1]]]]}
          ] do
        assert_raise FunctionClauseError, fn -> Terminal.Decoder.screen(invalid) end
      end
    end

    test "describes the screen" do
      term = start(cols: 10, rows: 2)
      :ok = Terminal.feed(term, "a \e[1;4;38;2;1;2;3;44m日本\e[0m\r\n\e[41m\e[K")
      screen = Terminal.screen(term)
      assert %{cols: 10, rows: 2, alternate: false, scrollback: 0} = screen
      assert %{row: 1, col: 0, shape: :block} = screen.cursor
      assert [first, second] = screen.lines

      assert Enum.any?(first.runs, fn run ->
               run.text =~ "日" and run.fg == {1, 2, 3} and run.bg == 4 and
                 run.attributes == [:bold] and run.underline == :single
             end)

      assert second.backgrounds == [%{first: 0, last: 10, color: 1}]
    end

    test "keeps scrollback and scrolls" do
      term = start(cols: 10, rows: 3)
      :ok = Terminal.feed(term, Enum.map_intersperse(1..10, "\r\n", &"line#{&1}"))
      text = Terminal.snapshot(term, scrollback: 100)
      assert text =~ "line1\n"
      :ok = Terminal.scroll(term, :top)
      assert %{scroll_offset: 7, scrollback: 7, lines: [line | _]} = Terminal.screen(term)
      assert [%{text: "line1"}] = line.runs
      assert Terminal.snapshot(term) == "line8\nline9\nline10"
      :ok = Terminal.scroll(term, -2)
      assert %{scroll_offset: 5} = Terminal.screen(term)
    end

    test "sends events" do
      term = start([])
      :ok = Terminal.feed(term, "\a\e]2;title\e\\\e]777;notify;head;body\e\\\e[6n")

      assert_receive {:bloodline, ^term, :bell}
      assert_receive {:bloodline, ^term, {:title, "title"}}
      assert_receive {:bloodline, ^term, {:notification, "head", "body"}}
      assert_receive {:bloodline, ^term, {:reply, "\e[1;1R"}}
    end

    test "decodes program status reports" do
      term = start([])
      title = Base.encode64("Tests")
      msg = Base.encode64("needs you", padding: false)

      :ok =
        Terminal.feed(term, [
          "\e]7501;state=blocked:kind=permission:progress=007:id=build/tests:app=claude",
          ":title=#{title}:msg=#{msg}:color=red\e\\",
          "\e]7501;state=clear\e\\"
        ])

      assert_receive {:bloodline, ^term, {:program_status, %{state: :blocked} = blocked}}

      assert blocked == %{
               state: :blocked,
               kind: :permission,
               progress: 7,
               id: "build/tests",
               app: "claude",
               title: "Tests",
               msg: "needs you",
               extra: %{"color" => "red"}
             }

      assert_receive {:bloodline, ^term, {:program_status, %{state: :clear} = clear}}
      assert %{kind: nil, progress: nil, id: nil, msg: nil, extra: extra} = clear
      assert extra == %{}
    end

    test "describes every cursor shape" do
      term = start([])

      for {parameter, shape} <- [{2, :block}, {4, :underline}, {6, :bar}] do
        :ok = Terminal.feed(term, "\e[#{parameter} q")
        assert %{cursor: %{shape: ^shape}} = Terminal.screen(term)
      end
    end

    test "has no command to signal" do
      assert Terminal.signal(start([]), :term) == {:error, :not_running}
    end

    test "leaves an unfinished sequence out of a snapshot if it is too long to keep" do
      term = start(cols: 20, rows: 3)
      :ok = Terminal.feed(term, "\e]0;" <> String.duplicate("x", 1_100_000))
      :ok = Terminal.feed(term, "rest")
      refute Terminal.snapshot(term, format: :vt) =~ "rest"
      :ok = Terminal.feed(term, "\e\\\e]0;next")
      assert Terminal.snapshot(term, format: :vt) |> String.ends_with?("\e]0;next")
    end

    test "announces a change once until the screen is read" do
      term = start([])
      :ok = Terminal.feed(term, "a")
      :ok = Terminal.feed(term, "b")
      assert_receive {:bloodline, ^term, :changed}
      refute_receive {:bloodline, ^term, :changed}, 50
      Terminal.snapshot(term)
      :ok = Terminal.feed(term, "c")
      assert_receive {:bloodline, ^term, :changed}
    end
  end
end
