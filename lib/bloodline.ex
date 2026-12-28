defmodule Bloodline do
  @moduledoc """
  Runs a [Blood](https://blood-lang.org) program in its own OS process.

  `start_link/2` returns `{:ok, pid}` for a GenServer linked to the caller. The
  GenServer starts the Blood program and exchanges requests, replies and
  events with it over stdin and stdout.

  Follow [Your first Blood program](https://hexdocs.pm/bloodline/readme.html#your-first-blood-program)
  to build `shout` with `Mix.Tasks.Compile.Bloodline`. In an app named `:my_app`,
  you can then run it from IEx.

      {:ok, pid} = Bloodline.start_link({:my_app, :shout})
      {:ok, "hello!"} = Bloodline.call(pid, :shout, %{text: "hello"})
      :ok = Bloodline.stop(pid)

  ## Events

  By default, the process that called `start_link/2` receives events as
  `{:bloodline, pid, {name, payload}}`, where `pid` identifies the GenServer.
  Set `:owner` to direct events elsewhere.

  ## Failures

  A program can reject a request and keep running. For example, a lookup
  service might return the error code `"missing"` for an unknown ID.

      case Bloodline.call(server, :lookup, %{id: 42}) do
        {:ok, value} -> value
        {:error, %Bloodline.Error{code: "missing"}} -> nil
        {:error, error} -> raise error
      end

  A call can also fail without a reply.

    * Method names must be atoms or valid UTF-8 strings. Invalid UTF-8 in
      a method name or string parameter raises `ArgumentError` in the caller.
      Wrap binary parameters in `binary/1` to send arbitrary bytes.
    * If the call times out, the caller exits with a timeout reason. The
      program can still finish the request.
    * If the Blood program exits, the GenServer stops with
      `{:program_exited, status}`. Callers waiting for replies exit. The
      GenServer's exit signal can also terminate the process that started it,
      even between calls. A supervisor can restart the GenServer and its
      Blood program.

  When the GenServer stops, it closes the program's stdin. The program must
  exit on EOF. Bloodline cannot force a program that ignores EOF to exit.

  ## Data

  Bloodline encodes messages with MessagePack. Atoms become strings except
  for `nil`, `true` and `false`. Avoid using an atom and a string with the same
  spelling as keys in one map. For example, `:hello` and `"hello"` both encode
  as `"hello"`, so one value can be lost.

  Bloodline sends Elixir binaries as UTF-8 strings. Wrap arbitrary bytes in
  `binary/1` and convert structs to maps before sending them.

  The encoded message limit is 64 MiB. Bloodline reserves 1 KiB for request
  headers, so the encoded method and parameters together can use up to
  64 MiB minus 1 KiB. Lists and maps in a request can nest up to 128 levels
  deep. If a request exceeds a limit or can't be encoded, Bloodline raises
  in the caller. If a reply is too large, `call/4` returns an error with the
  code `"too_large"`.
  """

  use GenServer

  alias Bloodline.Error
  alias Bloodline.Protocol

  @own_options [
    owner: nil,
    args: [],
    env: [],
    cd: nil,
    start_timeout: 5_000,
    decode_event: nil,
    first_call: nil
  ]
  @server_options [:name, :timeout, :debug, :spawn_opt, :hibernate_after]

  @type program :: {app :: atom(), name :: atom()} | Path.t()

  @type option ::
          {:owner, pid() | atom()}
          | {:args, [String.t()]}
          | {:env, Enumerable.t({String.t(), String.t() | nil})}
          | {:cd, Path.t()}
          | {:start_timeout, timeout()}
          | {:decode_event, (String.t(), term() -> term())}
          | {:first_call, {method :: atom() | String.t(), params :: term()}}
          | GenServer.option()

  @doc """
  Starts `program` and waits until it is ready.

  `program` is `{app, name}` for a program that the `:bloodline` compiler built
  for `app`, or the path of an executable.

  Startup failures return `{:error, reason}`. Common reasons include
  `{:program_not_found, path}`, `{:program_exited, status}`, `:start_timeout`,
  `{:unsupported_protocol, version}`, `:protocol_error` and
  `:not_a_bloodline_program`. In these cases the caller also receives an exit
  signal with the same reason.

  ## Options

    * `:owner` - the PID or registered name that receives events. Defaults to
      the process that called `start_link/2`. Under a supervisor, events are
      dropped unless you set this option.
    * `:args` - command-line arguments
    * `:env` - a map or list of environment variables to set, or to unset with
      `nil`
    * `:cd` - the working directory
    * `:start_timeout` - time in milliseconds to complete startup, including
      the optional `:first_call` (default: `5_000`)
    * `:decode_event` - a function that takes the name and payload of an event
      and returns the term to send in place of `{name, payload}`. It runs in the
      GenServer, so a slow decoder delays requests and an exception stops the
      GenServer.
    * `:first_call` - an initialization request, `{method, params}`, sent before
      any other request. `start_link/2` waits for the reply and discards
      the result on success. On an error reply, `start_link/2` returns
      `{:error, %Bloodline.Error{}}` without an exit signal.

  Other options, such as `:name`, are passed to `GenServer.start_link/3`.
  """
  @spec start_link(program(), [option()]) :: GenServer.on_start()
  def start_link(program, opts \\ []) do
    {server_opts, own} = Keyword.split(opts, @server_options)
    own = own |> Keyword.put_new(:owner, self()) |> Keyword.validate!(@own_options) |> Map.new()

    own = %{
      own
      | first_call: encode_first(own.first_call)
    }

    GenServer.start_link(__MODULE__, {program, own}, server_opts)
  end

  defp encode_first(nil), do: nil
  defp encode_first({method, params}), do: Protocol.encode(method, params)
  defp encode_first(_), do: raise(ArgumentError, "expected :first_call to be {method, params}")

  @doc "Returns a child specification for `program` or `{program, opts}`."
  def child_spec({program, opts}) when is_list(opts) do
    # Without an explicit owner, start_link/2 would send events to the supervisor.
    opts = Keyword.put_new(opts, :owner, nil)
    %{id: opts[:name] || program, start: {__MODULE__, :start_link, [program, opts]}}
  end

  def child_spec(program), do: child_spec({program, []})

  @doc """
  Calls `method` and waits for the reply.

  If the timeout expires, the caller exits, as with `GenServer.call/3`. The
  timeout does not cancel the request.
  """
  @spec call(GenServer.server(), atom() | String.t(), term(), timeout()) ::
          {:ok, term()} | {:error, Error.t()}
  def call(server, method, params \\ %{}, timeout \\ 5_000) do
    GenServer.call(server, {:call, Protocol.encode(method, params)}, timeout)
  end

  @doc """
  Sends a request without waiting for a reply. A return value of `:ok`
  doesn't confirm that the program received or processed the request.
  """
  @spec cast(GenServer.server(), atom() | String.t(), term()) :: :ok
  def cast(server, method, params \\ %{}) do
    GenServer.cast(server, {:cast, Protocol.encode(method, params)})
  end

  @doc "Stops the GenServer and closes the Blood program's stdin."
  @spec stop(GenServer.server()) :: :ok
  def stop(server), do: GenServer.stop(server)

  @doc "Marks data as bytes, which don't have to be valid UTF-8."
  @spec binary(iodata()) :: term()
  def binary(data), do: data |> IO.iodata_to_binary() |> Msgpax.Bin.new()

  @doc "Returns the path of a program that the `:bloodline` compiler built for `app`."
  @spec path(atom(), atom()) :: Path.t()
  def path(app, name), do: Application.app_dir(app, ["priv", "bloodline", to_string(name)])

  @impl true
  def init({program, opts}) do
    executable = executable(program)

    if File.regular?(executable) do
      open(executable, opts)
    else
      {:stop, {:program_not_found, executable}}
    end
  end

  defp executable({app, name}), do: path(app, name)
  defp executable(path) when is_binary(path), do: Path.expand(path)

  defp open(executable, opts) do
    port_opts =
      [:binary, :exit_status, packet: 4, args: opts.args, env: env(opts.env)] ++
        if(opts.cd, do: [cd: opts.cd], else: [])

    port = Port.open({:spawn_executable, executable}, port_opts)

    state = %{
      port: port,
      owner: opts.owner,
      decode_event: opts.decode_event || (&{&1, &2}),
      next_id: 1,
      pending: %{}
    }

    # If the program is ready before this fires, handle_info/2 ignores the timer's message.
    timer =
      if opts.start_timeout != :infinity,
        do: :erlang.start_timer(opts.start_timeout, self(), :start)

    with :ok <- await_hello(port, timer),
         :ok <- first_call(state, opts.first_call, timer),
         do: {:ok, state}
  end

  defp await_hello(port, timer) do
    version = Protocol.version()

    case next_message(port, timer) do
      {:hello, ^version} -> :ok
      {:hello, version} -> {:stop, {:unsupported_protocol, version}}
      {:stop, reason} -> {:stop, reason}
      _other -> {:stop, :not_a_bloodline_program}
    end
  end

  defp first_call(_state, nil, _timer), do: :ok

  defp first_call(state, body, timer) do
    Port.command(state.port, Protocol.call(0, body))
    await_first_reply(state, timer)
  end

  defp await_first_reply(state, timer) do
    case next_message(state.port, timer) do
      {:reply, 0, {:ok, _result}} ->
        :ok

      # Unlike :stop, this doesn't exit the caller of start_link/2.
      {:reply, 0, {:error, error}} ->
        {:error, error}

      {:event, name, payload} ->
        send_event(state, name, payload)
        await_first_reply(state, timer)

      {:stop, reason} ->
        {:stop, reason}

      _other ->
        {:stop, :protocol_error}
    end
  end

  # GenServer only calls handle_info/2 after init/1 returns, so this receives messages itself.
  defp next_message(port, timer) do
    receive do
      {^port, {:data, frame}} -> Protocol.decode(frame)
      {^port, {:exit_status, status}} -> {:stop, {:program_exited, status}}
      {:timeout, ^timer, :start} -> {:stop, :start_timeout}
    end
  end

  defp env(vars) do
    for {name, value} <- vars do
      {String.to_charlist(name), if(value, do: String.to_charlist(value), else: false)}
    end
  end

  @impl true
  def handle_call({:call, body}, from, state) do
    id = state.next_id
    Port.command(state.port, Protocol.call(id, body))
    {:noreply, %{state | next_id: id + 1, pending: Map.put(state.pending, id, from)}}
  end

  @impl true
  def handle_cast({:cast, body}, state) do
    Port.command(state.port, Protocol.cast(body))
    {:noreply, state}
  end

  @impl true
  def handle_info({port, {:data, frame}}, %{port: port} = state) do
    case Protocol.decode(frame) do
      {:reply, id, result} ->
        reply(state, id, result)

      {:event, name, payload} ->
        send_event(state, name, payload)
        {:noreply, state}

      _other ->
        {:stop, :protocol_error, state}
    end
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    {:stop, {:program_exited, status}, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp reply(state, id, result) do
    case Map.pop(state.pending, id) do
      {nil, _} ->
        {:stop, :protocol_error, state}

      {from, pending} ->
        GenServer.reply(from, result)
        {:noreply, %{state | pending: pending}}
    end
  end

  defp send_event(state, name, payload) do
    notify(state.owner, {:bloodline, self(), state.decode_event.(name, payload)})
  end

  defp notify(owner, message) when is_pid(owner), do: send(owner, message)

  defp notify(owner, message) when is_atom(owner) do
    if pid = Process.whereis(owner), do: send(pid, message)
  end
end
