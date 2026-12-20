defmodule Pea.MCP.StdioTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Pea.MCP.{Message, Stdio}

  @server Path.expand("../../support/stdio_server.exs", __DIR__)

  setup do
    dir = Path.join(System.tmp_dir!(), "pea_mcp_stdio_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir, log: Path.join(dir, "received.log"), stderr: Path.join(dir, "stderr.log")}
  end

  defp opts(context, script, extra \\ []) do
    env =
      [{"MCP_TEST_SCRIPT", JSON.encode!(script)}, {"MCP_TEST_LOG", context.log}] ++
        Keyword.get(extra, :env, [])

    Keyword.merge(
      [id: "test", command: "elixir", args: [@server], env: env, stderr: context.stderr],
      Keyword.delete(extra, :env)
    )
  end

  defp start!(context, script \\ %{}, extra \\ []),
    do: start_supervised!({Stdio, opts(context, script, extra)})

  # Starts directly, for a start that fails. The failure exits the linked caller.
  defp start(context, script, extra \\ []) do
    Process.flag(:trap_exit, true)
    Stdio.start_link(opts(context, script, extra))
  end

  defp call(server, method, params \\ %{}),
    do: Stdio.request(server, Message.request(method, params), 10_000)

  # The decoded lines the server received, and the OS pids it started with.
  defp received(context) do
    lines = context.log |> File.read!() |> String.split("\n", trim: true)
    {pids, messages} = Enum.split_with(lines, &String.starts_with?(&1, "pid "))

    {Enum.map(pids, &String.replace_prefix(&1, "pid ", "")), Enum.map(messages, &JSON.decode!/1)}
  end

  defp alive?(os_pid),
    do: match?({_, 0}, System.cmd("kill", ["-0", os_pid], stderr_to_stdout: true))

  describe "start" do
    test "sends server/discover, then takes requests", context do
      server = start!(context, %{"tools/list" => %{"result" => %{"tools" => []}}})

      assert call(server, "tools/list") == {:ok, %{"tools" => []}}

      {[_pid], [discover, list]} = received(context)
      assert discover["method"] == "server/discover"

      assert discover["params"]["_meta"]["io.modelcontextprotocol/protocolVersion"] ==
               "2026-07-28"

      assert list["method"] == "tools/list"
    end

    test "fails for a server without 2026-07-28", context do
      script = %{"server/discover" => %{"result" => %{"supportedVersions" => ["2025-11-25"]}}}

      assert {:error, %Pea.Error{type: :protocol, message: message}} = start(context, script)
      assert message == ~s(the MCP server supports ["2025-11-25"], not "2026-07-28")
    end

    test "fails for a server that doesn't answer", context do
      script = %{"server/discover" => %{"silent" => true}}

      assert {:error, %Pea.Error{type: :timeout}} = start(context, script, startup_timeout: 1_500)
    end

    test "fails for a server that exits", context do
      script = %{"server/discover" => %{"exit" => 2}}

      assert {:error,
              %Pea.Error{
                type: :transport,
                message: "the MCP server exited with status 2 at start"
              }} =
               start(context, script)
    end

    test "fails for a command that isn't there", context do
      assert {:error,
              %Pea.Error{
                type: :transport,
                message: ~s(can't find the command "no-such-mcp-server")
              }} =
               start(context, %{}, command: "no-such-mcp-server")
    end
  end

  describe "requests" do
    test "replies reach their callers in any order", context do
      script = %{
        "tools/call:slow" => %{"delay_ms" => 500, "result" => %{"n" => "slow"}},
        "tools/call:fast" => %{"result" => %{"n" => "fast"}}
      }

      server = start!(context, script)
      test = self()

      for name <- ["slow", "fast"] do
        spawn_link(fn -> send(test, {name, call(server, "tools/call", %{"name" => name})}) end)
        Process.sleep(50)
      end

      assert_receive {first, {:ok, %{"n" => first}}}, 5_000
      assert_receive {second, {:ok, %{"n" => second}}}, 5_000
      assert {first, second} == {"fast", "slow"}
    end

    test "returns an error the server sent", context do
      server =
        start!(context, %{
          "tools/call" => %{"error" => %{"code" => -32602, "message" => "Unknown tool"}}
        })

      assert {:error, %Pea.MCP.Error{type: :invalid_params, message: "Unknown tool"}} =
               call(server, "tools/call", %{"name" => "t"})
    end

    test "skips notifications before the reply", context do
      progress = %{"method" => "notifications/progress", "params" => %{"progress" => 1}}

      server =
        start!(context, %{"tools/call" => %{"before" => [progress], "result" => %{"ok" => true}}})

      assert call(server, "tools/call", %{"name" => "t"}) == {:ok, %{"ok" => true}}
    end

    test "reads a reply longer than one port read", context do
      server = start!(context, %{"tools/list" => %{"pad" => 300_000}})

      assert {:ok, %{"pad" => pad}} = call(server, "tools/list")
      assert byte_size(pad) == 300_000
    end

    test "logs a line that isn't JSON-RPC and keeps going", context do
      server = start!(context, %{"tools/list" => %{"before" => [%{"not" => "json-rpc"}]}})

      log = capture_log(fn -> assert {:ok, _result} = call(server, "tools/list") end)
      assert log =~ "MCP server test wrote a line that is not JSON-RPC"
    end
  end

  test "stderr goes to the server's file", context do
    server = start!(context, %{"tools/list" => %{"stderr" => "warming up\n"}})

    assert {:ok, _result} = call(server, "tools/list")
    assert File.read!(context.stderr) =~ "warming up"
  end

  test "stderr defaults to a file named for the id", context do
    id = "stdio_test_#{System.unique_integer([:positive])}"
    path = Path.join([System.tmp_dir!(), "pea_mcp", "#{id}.stderr.log"])
    on_exit(fn -> File.rm(path) end)

    opts =
      opts(context, %{"tools/list" => %{"stderr" => "hello\n"}})
      |> Keyword.merge(id: id)
      |> Keyword.delete(:stderr)

    server = start_supervised!({Stdio, opts})

    assert {:ok, _result} = call(server, "tools/list")
    assert File.read!(path) =~ "hello"
  end

  # Waits for the server to receive a message that matches `fun`.
  defp eventually_received(context, fun, wait \\ 5_000) do
    {_pids, messages} = received(context)

    cond do
      message = Enum.find(messages, fun) ->
        message

      wait <= 0 ->
        flunk("the server never received a matching message: #{inspect(messages)}")

      true ->
        Process.sleep(50)
        eventually_received(context, fun, wait - 50)
    end
  end

  defp cancelled?(id),
    do: &match?(%{"method" => "notifications/cancelled", "params" => %{"requestId" => ^id}}, &1)

  describe "cancelling" do
    test "a caller that exits cancels its request", context do
      server = start!(context, %{"tools/call:hang" => %{"silent" => true}})
      request = Message.request("tools/call", %{"name" => "hang"}, id: 41)

      caller = spawn(fn -> Stdio.request(server, request) end)
      eventually_received(context, &match?(%{"id" => 41}, &1))
      Process.exit(caller, :kill)

      cancel = eventually_received(context, cancelled?(41))
      assert cancel["params"]["reason"] == "the caller exited"
      refute Map.has_key?(cancel, "id")

      assert {:ok, _result} = call(server, "tools/list")
    end

    test "a timeout returns an error and cancels the request", context do
      server = start!(context, %{"tools/call:hang" => %{"silent" => true}})
      request = Message.request("tools/call", %{"name" => "hang"}, id: 42)

      assert {:error,
              %Pea.Error{type: :timeout, message: "the MCP server did not reply within 300 ms"}} =
               Stdio.request(server, request, 300)

      cancel = eventually_received(context, cancelled?(42))
      assert cancel["params"]["reason"] == "the request timed out"
    end

    test "a reply after the timeout is dropped", context do
      server =
        start!(context, %{
          "tools/call:late" => %{"delay_ms" => 600, "result" => %{"late" => true}}
        })

      request = Message.request("tools/call", %{"name" => "late"}, id: 43)

      log =
        capture_log(fn ->
          assert {:error, %Pea.Error{type: :timeout}} = Stdio.request(server, request, 200)
          Process.sleep(800)
          assert {:ok, %{"resultType" => "complete"}} = call(server, "tools/list")
        end)

      refute log =~ "43"
      refute_received {_ref, {:ok, %{"late" => true}}}
    end

    test "a request that gets its reply is not cancelled", context do
      server = start!(context, %{"tools/list" => %{"result" => %{"tools" => []}}})
      request = Message.request("tools/list", %{}, id: 44)

      assert {:ok, _result} = Stdio.request(server, request, 300)
      Process.sleep(500)

      {_pids, messages} = received(context)
      refute Enum.any?(messages, cancelled?(44))
    end
  end

  describe "an exit" do
    test "fails the waiting requests, then restarts on the next request", context do
      server = start!(context, %{"tools/call:boom" => %{"exit" => 3}})

      capture_log(fn ->
        assert {:error,
                %Pea.Error{type: :transport, message: "the MCP server exited with status 3"}} =
                 call(server, "tools/call", %{"name" => "boom"})
      end)

      assert {:error,
              %Pea.Error{type: :transport, message: "the MCP server exited and restarts in " <> _}} =
               call(server, "tools/list")

      Process.sleep(150)
      assert {:ok, _result} = call(server, "tools/list")

      {pids, _messages} = received(context)
      assert length(pids) == 2
    end
  end

  describe "shutdown" do
    test "closes stdin and the server exits", context do
      start!(context)
      {[os_pid], _messages} = received(context)
      assert alive?(os_pid)

      :ok = stop_supervised({Stdio, "test"})
      refute alive?(os_pid)
    end

    test "kills a server that ignores stdin closing and SIGTERM", context do
      start!(context, %{}, env: [{"MCP_TEST_HOLD", "1"}])
      {[os_pid], _messages} = received(context)

      :ok = stop_supervised({Stdio, "test"})
      refute alive?(os_pid)
    end
  end
end
