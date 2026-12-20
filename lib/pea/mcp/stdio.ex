defmodule Pea.MCP.Stdio do
  @options [
    id: [
      type: {:custom, Pea.MCP.Client, :validate_name, []},
      required: true,
      doc: "The server's id. Letters, digits, `_` and `-`. Names the stderr file and log lines."
    ],
    command: [
      type: :string,
      required: true,
      doc: "The executable. A bare name is looked up on `PATH`."
    ],
    args: [type: {:list, :string}, default: [], doc: "The command's arguments."],
    env: [
      type: {:list, {:tuple, [:string, :string]}},
      default: [],
      doc: "Environment variables added for the command, such as tokens."
    ],
    cd: [type: :string, doc: "The command's working directory. Defaults to the current one."],
    stderr: [
      type: :string,
      doc:
        "The file the command's stderr is appended to. Defaults to `<tmp>/pea_mcp/<id>.stderr.log`."
    ],
    startup_timeout: [
      type: :pos_integer,
      default: 10_000,
      doc: "Milliseconds to wait for the server's `server/discover` reply at start."
    ],
    name: [type: :any, doc: "The process name, as for `GenServer.start_link/3`."]
  ]

  @moduledoc """
  Runs an MCP server as a child process and sends it requests over stdio.

  Start one per server under your supervisor. Every session can share it.

      children = [
        {Pea.MCP.Stdio,
         id: "github",
         name: MyApp.GitHubMCP,
         command: "github-mcp-server",
         args: ["stdio"],
         env: [{"GITHUB_TOKEN", token}]}
      ]

  ## Start

  The process starts the command and sends `server/discover`. `start_link/1` returns
  `{:error, %Pea.Error{}}` when the command doesn't start, the server doesn't reply
  within `:startup_timeout`, or the server doesn't list protocol version
  `2026-07-28`.

  ## stderr

  The command's stderr is appended to a file, one per server. The default is
  `<tmp>/pea_mcp/<id>.stderr.log`. Set `:stderr` to use another path.

  ## Cancelling

  A request waits up to its timeout for a reply. After that it returns
  `{:error, %Pea.Error{type: :timeout}}`. A caller that exits stops waiting too. In
  both cases the server gets `notifications/cancelled` for the request. A reply that
  arrives afterwards is dropped.

  ## Exits

  When the server exits, every waiting request returns
  `{:error, %Pea.Error{type: :transport}}`. The next request starts the server again.
  A request sent sooner than the restart delay returns the same error. The delay
  starts at 100 ms, doubles up to 5 s after each exit, and resets after a reply.

  ## Shutdown

  Stopping the process closes the server's stdin. A server still running after 2 s
  gets SIGTERM, and after 2 s more, SIGKILL. The stop returns once the server has
  exited, or 2 s after SIGKILL.

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  use GenServer

  alias Pea.MCP.Message

  require Logger

  @line 65_536
  @first_backoff 100
  @max_backoff 5_000
  @stop_wait 2_000

  # Runs the command with stderr appended to $PEA_MCP_STDERR. The command and its
  # arguments arrive as $0 and $@, so nothing is quoted twice.
  @wrapper ~S(exec "$0" "$@" 2>>"$PEA_MCP_STDERR")

  @doc false
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: {__MODULE__, Keyword.fetch!(opts, :id)},
      start: {__MODULE__, :start_link, [opts]},
      shutdown: 3 * @stop_wait + 2_000
    }
  end

  @doc """
  Starts the server process and the command.

  Raises `NimbleOptions.ValidationError` for invalid options.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    opts = NimbleOptions.validate!(opts, @options)
    {name, opts} = Keyword.pop(opts, :name)
    GenServer.start_link(__MODULE__, opts, if(name, do: [name: name], else: []))
  end

  @doc """
  Sends `request` to the server and returns the result.

  `request` is a map from `Pea.MCP.Message.request/3`. `timeout` is in milliseconds
  and defaults to 60 s.

      {:ok, result} = Pea.MCP.Stdio.request(MyApp.GitHubMCP, Pea.MCP.Message.request("tools/list"))
  """
  @spec request(GenServer.server(), Message.request(), timeout()) ::
          {:ok, map()} | {:error, Pea.MCP.Error.t() | Pea.Error.t()}
  def request(server, %{"id" => _id} = request, timeout \\ 60_000) do
    # The process enforces the timeout. The margin covers the trip back.
    call_timeout = if timeout == :infinity, do: :infinity, else: timeout + 1_000
    GenServer.call(server, {:request, request, timeout}, call_timeout)
  end

  @impl GenServer
  def init(opts) do
    Process.flag(:trap_exit, true)

    state = %{
      id: opts[:id],
      opts: opts,
      port: nil,
      os_pid: nil,
      buffer: [],
      pending: %{},
      backoff: @first_backoff,
      restart_at: nil
    }

    case open(state) do
      {:ok, state} ->
        case discover(state) do
          :ok ->
            {:ok, state}

          {:error, error} ->
            kill(state)
            {:stop, error}
        end

      {:error, error} ->
        {:stop, error}
    end
  end

  @impl GenServer
  def handle_call({:request, %{"id" => id} = request, timeout}, {caller, _tag} = from, state) do
    case running(state) do
      {:ok, state} ->
        send_line(state.port, request)

        waiting = %{
          from: from,
          monitor: Process.monitor(caller),
          timer:
            timeout != :infinity && Process.send_after(self(), {:timeout, id, timeout}, timeout)
        }

        {:noreply, %{state | pending: Map.put(state.pending, id, waiting)}}

      {:error, error} ->
        {:reply, {:error, error}, state}
    end
  end

  @impl GenServer
  def handle_info({port, {:data, {:noeol, chunk}}}, %{port: port} = state),
    do: {:noreply, %{state | buffer: [state.buffer | chunk]}}

  def handle_info({port, {:data, {:eol, chunk}}}, %{port: port} = state) do
    line = IO.iodata_to_binary([state.buffer | chunk])
    {:noreply, line(%{state | buffer: []}, line)}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    Logger.warning("MCP server #{state.id} exited with status #{status}")
    error = transport_error("the MCP server exited with status #{status}", %{status: status})

    for {_id, waiting} <- state.pending do
      forget(waiting)
      GenServer.reply(waiting.from, {:error, error})
    end

    {:noreply,
     %{
       state
       | port: nil,
         os_pid: nil,
         buffer: [],
         pending: %{},
         restart_at: now() + state.backoff,
         backoff: min(state.backoff * 2, @max_backoff)
     }}
  end

  def handle_info({:timeout, id, timeout}, state) do
    case Map.pop(state.pending, id) do
      {nil, _pending} ->
        {:noreply, state}

      {waiting, pending} ->
        forget(waiting)

        error =
          Pea.Error.new(:timeout, message: "the MCP server did not reply within #{timeout} ms")

        GenServer.reply(waiting.from, {:error, error})
        {:noreply, cancel(%{state | pending: pending}, id, "the request timed out")}
    end
  end

  def handle_info({:DOWN, monitor, :process, _caller, _reason}, state) do
    case Enum.find(state.pending, fn {_id, waiting} -> waiting.monitor == monitor end) do
      nil ->
        {:noreply, state}

      {id, waiting} ->
        forget(waiting)

        {:noreply,
         cancel(%{state | pending: Map.delete(state.pending, id)}, id, "the caller exited")}
    end
  end

  def handle_info({:EXIT, port, _reason}, %{port: port} = state), do: {:noreply, state}
  def handle_info(_message, state), do: {:noreply, state}

  @impl GenServer
  def terminate(_reason, state) do
    if state.port, do: stop(state)
    :ok
  end

  defp line(state, line) do
    case Message.decode(line) do
      {:ok, {:result, id, result}} -> reply(state, id, {:ok, result})
      {:ok, {:error, id, error}} -> reply(state, id, {:error, error})
      {:ok, {:notification, _method, _params}} -> state
      {:error, error} -> log(state, "wrote a line that is not JSON-RPC: #{error.message}")
    end
  end

  # A reply for an id that isn't waiting is late, after a timeout or a caller exit.
  defp reply(state, id, reply) do
    case Map.pop(state.pending, id) do
      {nil, _pending} ->
        state

      {waiting, pending} ->
        forget(waiting)
        GenServer.reply(waiting.from, reply)
        %{state | pending: pending, backoff: @first_backoff}
    end
  end

  defp forget(%{monitor: monitor, timer: timer}) do
    Process.demonitor(monitor, [:flush])
    _ = timer && Process.cancel_timer(timer)
    :ok
  end

  defp cancel(%{port: nil} = state, _id, _reason), do: state

  defp cancel(state, id, reason) do
    send_line(
      state.port,
      Message.notification("notifications/cancelled", %{"requestId" => id, "reason" => reason})
    )

    state
  end

  defp log(state, message) do
    Logger.warning("MCP server #{state.id} #{message}")
    state
  end

  defp running(%{port: port} = state) when port != nil, do: {:ok, state}

  defp running(state) do
    if now() >= state.restart_at do
      case open(state) do
        {:ok, state} -> {:ok, state}
        {:error, error} -> {:error, error}
      end
    else
      {:error,
       transport_error(
         "the MCP server exited and restarts in #{state.restart_at - now()} ms",
         %{}
       )}
    end
  end

  defp open(state) do
    opts = state.opts
    stderr = opts[:stderr] || Path.join([System.tmp_dir!(), "pea_mcp", "#{state.id}.stderr.log"])

    with {:ok, command} <- executable(opts[:command]),
         :ok <- File.mkdir_p(Path.dirname(stderr)) do
      env = [{"PEA_MCP_STDERR", stderr} | opts[:env]]

      port_opts =
        [
          :binary,
          :exit_status,
          line: @line,
          args: ["-c", @wrapper, command | opts[:args]],
          env: Enum.map(env, fn {key, value} -> {~c"#{key}", ~c"#{value}"} end)
        ] ++ if(opts[:cd], do: [cd: opts[:cd]], else: [])

      port = Port.open({:spawn_executable, System.find_executable("sh")}, port_opts)
      {:os_pid, os_pid} = Port.info(port, :os_pid)
      {:ok, %{state | port: port, os_pid: os_pid, buffer: []}}
    else
      {:error, %Pea.Error{} = error} ->
        {:error, error}

      {:error, reason} ->
        {:error, transport_error("can't create #{stderr}: #{inspect(reason)}", %{})}
    end
  end

  defp executable(command) do
    path = if String.contains?(command, "/"), do: command, else: System.find_executable(command)

    if path && File.regular?(path) do
      {:ok, path}
    else
      {:error, transport_error("can't find the command #{inspect(command)}", %{command: command})}
    end
  end

  # The startup probe. It reads the port directly, before the process takes requests.
  defp discover(state) do
    request = Message.request("server/discover")
    send_line(state.port, request)
    deadline = now() + state.opts[:startup_timeout]

    with {:ok, result} <- await(state, request["id"], deadline, []), do: supported(result)
  end

  defp await(state, id, deadline, buffer) do
    port = state.port

    receive do
      {^port, {:data, {:noeol, chunk}}} ->
        await(state, id, deadline, [buffer | chunk])

      {^port, {:data, {:eol, chunk}}} ->
        case Message.decode(IO.iodata_to_binary([buffer | chunk])) do
          {:ok, {:result, ^id, result}} -> {:ok, result}
          {:ok, {:error, ^id, error}} -> {:error, error}
          _other -> await(state, id, deadline, [])
        end

      {^port, {:exit_status, status}} ->
        {:error,
         transport_error("the MCP server exited with status #{status} at start", %{status: status})}
    after
      max(deadline - now(), 0) ->
        {:error,
         Pea.Error.new(:timeout, message: "the MCP server did not answer server/discover")}
    end
  end

  defp supported(result) do
    versions = Map.get(result, "supportedVersions")

    if is_list(versions) and Message.protocol_version() in versions do
      :ok
    else
      {:error,
       Pea.Error.new(:protocol,
         message:
           "the MCP server supports #{inspect(versions)}, not #{inspect(Message.protocol_version())}",
         detail: %{result: result}
       )}
    end
  end

  defp send_line(port, message), do: Port.command(port, [JSON.encode!(message), ?\n])

  defp stop(state) do
    Port.close(state.port)

    unless exited?(state.os_pid, now() + @stop_wait) do
      signal(state.os_pid, "-TERM")

      unless exited?(state.os_pid, now() + @stop_wait) do
        signal(state.os_pid, "-KILL")
        exited?(state.os_pid, now() + @stop_wait)
      end
    end
  catch
    :error, :badarg -> :ok
  end

  defp kill(%{port: port, os_pid: os_pid}) do
    if Port.info(port), do: Port.close(port)
    signal(os_pid, "-KILL")
  end

  defp exited?(os_pid, deadline) do
    cond do
      not alive?(os_pid) ->
        true

      now() >= deadline ->
        false

      true ->
        Process.sleep(50)
        exited?(os_pid, deadline)
    end
  end

  defp alive?(os_pid),
    do: match?({_, 0}, System.cmd("kill", ["-0", "#{os_pid}"], stderr_to_stdout: true))

  defp signal(os_pid, signal) do
    _ = System.cmd("kill", [signal, "#{os_pid}"], stderr_to_stdout: true)
    :ok
  end

  defp transport_error(message, detail),
    do: Pea.Error.new(:transport, message: message, detail: detail)

  defp now, do: System.monotonic_time(:millisecond)
end
