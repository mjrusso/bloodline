defmodule Bloodline.Terminal do
  @moduledoc ~S"""
  Runs a terminal emulator in a separate OS process.

  ## Running a shell

  Start a shell, send it keystrokes and read its final screen as HTML.

  ```elixir
  alias Bloodline.Terminal

  {:ok, shell} = Terminal.start_link(command: "bash", cols: 100, rows: 30)
  :ok = Terminal.write(shell, "ls\nexit\n")

  html =
    receive do
      {:bloodline, ^shell, {:exit, _status}} -> Terminal.snapshot(shell, format: :html)
    end

  Terminal.stop(shell)
  html
  ```

  `shell` is the PID of the Elixir GenServer that manages the emulator.
  The Blood program connects the command to a pseudoterminal (PTY).
  Use `os_pid/1` for the command's OS process ID while it runs.

  The terminal stays open after the command exits so you can read the final
  screen. Call `stop/1` to close the terminal and kill any running command.

  ## Replaying output

  Without a command, the emulator runs without a PTY. Use `feed/2` to
  display output from SSH or a recording. Reading the screen after each
  chunk lets the terminal send the next `:changed` event.

  ```elixir
  alias Bloodline.Terminal

  {:ok, term} = Terminal.start_link()

  for chunk <- ["hello", " world"] do
    :ok = Terminal.feed(term, chunk)

    receive do
      {:bloodline, ^term, :changed} -> IO.puts(String.trim_trailing(Terminal.snapshot(term)))
    end
  end

  Terminal.stop(term)
  ```

  This prints `hello`, then `hello world`. Use `screen/1` for text, colors
  and cursor position.

  ## Events

  The owner receives `{:bloodline, pid, event}` with the GenServer PID.
  By default the owner is the caller of `start_link/1`. Under a supervisor,
  set `:owner` explicitly.

    * `:changed` - new output arrived from the PTY or `feed/2`. The terminal
      sends this once until you call `snapshot/2`, `request_snapshot/2` or
      `screen/1`. Resizing and scrolling alone do not trigger `:changed`.
    * `{:exit, {:code, code}}`, `{:exit, {:signal, number}}` or
      `{:exit, :unknown}` - the command exited. The terminal processes pending
      output and closes the PTY before sending this event. Background processes
      can no longer update the screen.
    * `{:output, data}` - bytes read from the PTY, including any echoed input
      and newline conversions. Only with `output: true`. Other events come
      after the output that caused them.
    * `{:snapshot, ref, contents}` - the answer to `request_snapshot/2`
    * `:bell` - the command rang the bell
    * `{:title, title}` - the command set the window title
    * `{:cwd, url}` - the shell reported its working directory (OSC 7)
    * `{:notification, title, body}` - a desktop notification (OSC 9 or 777)
    * `{:program_status, status}` - a program status report (OSC 7501). See
      `t:program_status/0`.
    * `{:reply, data}` - the emulator's answer to a query, only when there is no
      command to send it to

  ## Streaming output

  Set `output: true` to log the bytes read from the PTY or forward them to a
  viewer such as xterm.js. To connect a viewer after the command starts,
  call `request_snapshot/2` with `format: :vt`. Process events in mailbox
  order. For the new viewer, skip output until the snapshot with the matching
  reference arrives. Send that snapshot, then forward each subsequent
  `:output` event.

  Start with a fresh viewer that has the same number of rows and columns as
  the source terminal. A VT snapshot assumes the cursor is at the top left
  of a blank screen. Fully reset the viewer before replaying a replacement
  snapshot. Resize the viewer whenever you resize the terminal, since resizing
  produces no `:output` event.

  A `receive` that matches only the snapshot leaves earlier output in the
  mailbox. Forwarding those bytes would replay output the snapshot already
  includes. A synchronous `snapshot/2` reply gives you no way to tell which
  output to skip.

  A VT snapshot omits unfinished sequences longer than 1 MiB. If replay
  diverges, request another snapshot after the sequence ends. Bytes passed
  to `feed/2` affect the screen but produce no `:output` events.

  There is no flow control. If the command produces output faster than the
  owner handles it, unread `:output` events accumulate in the owner's mailbox
  and can exhaust available memory.

  With `output: false`, the terminal sends just one `:changed` event until
  you read the screen. It still sends every `:bell` and `:title` event.

  ## Supervision

  Under a supervisor, set `:owner` to the registered name of the process that
  handles the events. Without it, the events are dropped. Start the owner first, so
  that it doesn't miss any:

      children = [
        MyApp.Shell,
        {Bloodline.Terminal, name: MyApp.Terminal, owner: MyApp.Shell, command: "bash"}
      ]

      Supervisor.start_link(children, strategy: :rest_for_one)

  Here `MyApp.Shell` is a `GenServer` registered under its own name. It receives
  the events in `handle_info/2`, and any process can use the terminal by name, as
  in `Bloodline.Terminal.write(MyApp.Terminal, "ls\n")`.

  If the Blood program fails, the supervisor restarts the terminal, with a new
  command and an empty screen. When only the command exits, the terminal stays open
  and isn't restarted. To run the command again, call `stop/1` when the `:exit`
  event arrives, and the supervisor starts a new terminal.
  """

  alias Bloodline.Terminal.Decoder

  @start_defaults [
    command: nil,
    args: [],
    cd: nil,
    env: %{},
    cols: 80,
    rows: 24,
    scrollback: 10_000,
    output: false
  ]

  @type terminal :: GenServer.server()

  @typedoc "`nil` is the default color. An integer is a palette index."
  @type color :: nil | 0..255 | {byte(), byte(), byte()}

  @type run :: %{
          col: non_neg_integer(),
          text: String.t(),
          fg: color(),
          bg: color(),
          attributes: [atom()],
          underline: nil | :single | :double | :curly | :dotted | :dashed
        }

  @typedoc "A background color from `first` up to, but not including, `last`."
  @type background :: %{first: non_neg_integer(), last: pos_integer(), color: color()}

  @type screen :: %{
          cols: pos_integer(),
          rows: pos_integer(),
          alternate: boolean(),
          scrollback: non_neg_integer(),
          scroll_offset: non_neg_integer(),
          cursor:
            nil
            | %{
                row: non_neg_integer(),
                col: non_neg_integer(),
                shape: :block | :underline | :bar,
                blink: boolean()
              },
          lines: [%{runs: [run()], backgrounds: [background()]}]
        }

  @typedoc """
  A single character, such as `"a"`, or the name of a key. The function keys are
  `:f1` to `:f35`.
  """
  @type key ::
          String.t()
          | :enter
          | :tab
          | :backspace
          | :escape
          | :insert
          | :delete
          | :left
          | :right
          | :up
          | :down
          | :home
          | :end
          | :page_up
          | :page_down
          | (function_key :: atom())

  @type modifier :: :shift | :alt | :ctrl | :super

  @typedoc """
  A program status report. Fields that weren't sent are `nil`.

  A `:state` of `:clear` means that the program's earlier report no longer
  applies. `:kind` says what a `:blocked` program is waiting for. `:extra` has
  the fields that the protocol doesn't define, as they were sent.
  """
  @type program_status :: %{
          state: :idle | :working | :done | :blocked | :error | :clear,
          kind: :permission | :question | :auth | nil,
          progress: 0..100 | nil,
          id: String.t() | nil,
          app: String.t() | nil,
          title: String.t() | nil,
          msg: String.t() | nil,
          extra: %{String.t() => String.t()}
        }

  @typedoc "What the owner receives in `{:bloodline, pid, event}`."
  @type event ::
          :changed
          | :bell
          | {:exit, {:code, non_neg_integer()} | {:signal, pos_integer()} | :unknown}
          | {:output, binary()}
          | {:snapshot, reference(), binary()}
          | {:title, String.t()}
          | {:cwd, String.t()}
          | {:notification, title :: String.t(), body :: String.t()}
          | {:program_status, program_status()}
          | {:reply, binary()}

  @typedoc """
  `:ok` means the terminal accepted the input. The command may not
  have read it yet. Some input events produce no bytes in the current mode.

  `{:error, :not_running}` means there is no running command.
  `{:error, :input_full}` means the new input would exceed the 4 MiB queue
  limit. The terminal rejects the entire write. Split larger writes into
  smaller chunks. Automatic replies share this queue and are dropped if
  they don't fit.
  """
  @type input_result :: :ok | {:error, :not_running | :input_full}

  @type snapshot_option :: {:format, :plain | :html | :vt} | {:scrollback, non_neg_integer()}

  @doc """
  Starts a terminal.

  ## Options

    * `:command` - the executable to run. The terminal looks up bare names in `PATH`.
    * `:args` - a list of strings. Pass arguments separately from the executable,
      as in `command: "ls", args: ["-la"]`.
    * `:cd` - the command's working directory
    * `:env` - a map or list of environment variables. Use a string to set a
      variable or `nil` to unset it. If omitted, `TERM` defaults to
      `xterm-256color` and `COLORTERM` to `truecolor`.
    * `:cols` and `:rows` - the size (default: 80 by 24)
    * `:scrollback` - the number of lines to keep (default: `10_000`)
    * `:output` - whether to send `:output` events (default: `false`). See
      [Streaming output](#module-streaming-output) for the memory this can use.

  Also takes the `:owner` and `:start_timeout` options of `Bloodline.start_link/2`,
  and `GenServer` options such as `:name`.

  Returns `{:error, {:spawn_failed, message}}` if the command can't be started.
  """
  @spec start_link(keyword()) :: {:ok, pid()} | {:error, term()}
  def start_link(opts \\ []) do
    {start, opts} = Keyword.split(opts, Keyword.keys(@start_defaults))
    params = @start_defaults |> Keyword.merge(start) |> Map.new() |> Map.update!(:env, &Map.new/1)
    opts = Keyword.merge(opts, decode_event: &Decoder.event/2, first_call: {:start, params})

    case Bloodline.start_link({:bloodline, :terminal}, opts) do
      {:error, %Bloodline.Error{code: "spawn_failed", message: message}} ->
        {:error, {:spawn_failed, message}}

      {:error, %Bloodline.Error{code: "bad_argument", message: message}} ->
        raise ArgumentError, message

      result ->
        result
    end
  end

  @doc """
  Returns a child specification using the options accepted by `start_link/1`.

  Events are dropped unless you set `:owner`. The `:id` is the `:name`, or
  `Bloodline.Terminal` if there is none, so give each terminal under a supervisor
  its own name.
  """
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    opts = Keyword.put_new(opts, :owner, nil)
    %{id: opts[:name] || __MODULE__, start: {__MODULE__, :start_link, [opts]}}
  end

  @doc "Queues bytes for the command. See `t:input_result/0` for delivery and queue limits."
  @spec write(terminal(), iodata()) :: input_result()
  def write(terminal, data), do: input(terminal, :write, %{data: Bloodline.binary(data)})

  @doc """
  Encodes a key using the current terminal modes. An unknown key or modifier
  raises `ArgumentError`.

      Bloodline.Terminal.key(term, "c", [:ctrl])
  """
  @spec key(terminal(), key(), [modifier()]) :: input_result()
  def key(terminal, key, mods \\ []) do
    input(terminal, :key, %{key: key, mods: mods})
  end

  @doc """
  Sends a mouse event at a zero-based cell. Does nothing unless the command has
  turned on mouse reporting.

  ## Options

    * `:button` - `:left`, `:middle`, `:right`, `:wheel_up`, `:wheel_down` or
      `:none` (default)
    * `:action` - `:press` (default), `:release` or `:move`
    * `:col` and `:row` - the cell (default: `0`)
    * `:mods` - a list of modifiers (default: `[]`)
  """
  @spec mouse(terminal(), keyword()) :: input_result()
  def mouse(terminal, event) do
    event = Keyword.validate!(event, button: :none, action: :press, col: 0, row: 0, mods: [])

    input(terminal, :mouse, Map.new(event))
  end

  @doc "Pastes text using bracketed paste mode when enabled."
  @spec paste(terminal(), String.t()) :: input_result()
  def paste(terminal, text) when is_binary(text), do: input(terminal, :paste, %{text: text})

  @doc "Tells the command that the terminal gained or lost focus, if it asked for focus events."
  @spec focus(terminal(), boolean()) :: input_result()
  def focus(terminal, focused?) when is_boolean(focused?) do
    input(terminal, :focus, %{focused: focused?})
  end

  @doc """
  Feeds bytes directly to the emulator. The terminal neither forwards these
  bytes to the command nor emits `:output` events for them.

  If the bytes contain terminal queries, the emulator queues its replies
  for the running command. With no command, it emits `:reply` events.
  """
  @spec feed(terminal(), iodata()) :: :ok
  def feed(terminal, data) do
    nil = request(terminal, :feed, %{data: Bloodline.binary(data)})
    :ok
  end

  @doc "Resizes the emulator and the PTY. Raises `Bloodline.Error` on a PTY error."
  @spec resize(terminal(), cols :: 1..65_535, rows :: 1..65_535) :: :ok
  def resize(terminal, cols, rows) do
    nil = request(terminal, :resize, %{cols: cols, rows: rows})
    :ok
  end

  @doc """
  Scrolls the view to `:top` or `:bottom`, or up by a number of lines (down if negative).

  Scrolling changes the rows returned by `screen/1`. Both `snapshot/2` and
  `request_snapshot/2` always capture the live screen.
  """
  @spec scroll(terminal(), :top | :bottom | integer()) :: :ok
  def scroll(terminal, to) when to in [:top, :bottom] or is_integer(to) do
    nil = request(terminal, :scroll, if(is_integer(to), do: %{by: to}, else: %{to: to}))
    :ok
  end

  @doc "Signals the command and its session. Raises `Bloodline.Error` on a PTY error."
  @spec signal(terminal(), :hup | :int | :quit | :term | :kill) :: :ok | {:error, :not_running}
  def signal(terminal, signal), do: input(terminal, :signal, %{signal: signal})

  @doc "Returns the operating system's process ID for the command, or `nil` if none is running."
  @spec os_pid(terminal()) :: pos_integer() | nil
  def os_pid(terminal), do: request(terminal, :pid)

  @doc """
  Returns the live screen as plain text, HTML or a VT byte stream.
  Use `screen/1` to read the rows visible after scrolling.

  ## Options

    * `:format` - `:plain` (default) or `:html` returns text. Use `:vt` to
      reproduce the screen, cursor and modes in a fresh or fully reset
      terminal with the same dimensions. The bytes may end in an incomplete
      UTF-8 character or escape sequence. Unfinished sequences longer than
      1 MiB are omitted.
    * `:scrollback` - how many lines of scrollback to include (default: `0`)

  Raises `Bloodline.Error` if the snapshot is larger than 64 MiB.
  """
  @spec snapshot(terminal(), [snapshot_option()]) :: binary()
  def snapshot(terminal, opts \\ []), do: request(terminal, :snapshot, snapshot_params!(opts))

  @doc """
  Waits for the emulator to send the snapshot event, then returns the
  reference that identifies it.

  The terminal's owner receives `{:snapshot, ref, contents}` even when
  another process makes the request. With no owner, the event is dropped.

  The snapshot reflects the screen after all preceding `:output` events
  and before any later ones. It also reflects data supplied via `feed/2`.
  The options and size limit are the same as for `snapshot/2`.
  """
  @spec request_snapshot(terminal(), [snapshot_option()]) :: reference()
  def request_snapshot(terminal, opts \\ []) do
    ref = make_ref()
    encoded = ref |> :erlang.term_to_binary() |> Bloodline.binary()
    nil = request(terminal, :request_snapshot, Map.put(snapshot_params!(opts), :ref, encoded))
    ref
  end

  @doc """
  Returns the visible screen as rows of styled text runs and background spans.

  Rows and columns start at zero. A run's `:col` is its first terminal cell.
  A wide character such as `日` occupies two cells but uses three UTF-8 bytes.
  Position each run using its column, regardless of the previous run's byte
  length. Cells outside the runs are blank. A background span covers cells
  from `:first` up to but excluding `:last`, including blank cells.
  """
  @spec screen(terminal()) :: screen()
  def screen(terminal), do: terminal |> request(:screen) |> Decoder.screen()

  @doc "Closes the terminal and kills the command if it is running."
  @spec stop(terminal()) :: :ok
  defdelegate stop(terminal), to: Bloodline

  defp request(terminal, method, params \\ %{}) do
    {:ok, result} = call(terminal, method, params)
    result
  end

  defp input(terminal, method, params) do
    with {:ok, nil} <- call(terminal, method, params), do: :ok
  end

  defp call(terminal, method, params) do
    case Bloodline.call(terminal, method, params) do
      {:ok, result} -> {:ok, result}
      {:error, %{code: "not_running"}} -> {:error, :not_running}
      {:error, %{code: "input_full"}} -> {:error, :input_full}
      {:error, %{code: "bad_argument", message: message}} -> raise ArgumentError, message
      {:error, %Bloodline.Error{} = error} -> raise error
    end
  end

  defp snapshot_params!(opts) do
    opts |> Keyword.validate!(format: :plain, scrollback: 0) |> Map.new()
  end
end
