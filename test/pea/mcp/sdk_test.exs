defmodule Pea.MCP.SDKTest do
  use ExUnit.Case, async: true

  alias Pea.MCP.{Client, Stdio}
  alias Pea.MCP.Test.Model
  alias Pea.Storage.Memory
  alias Pea.Tool.Context

  @moduletag :external

  # The official TypeScript SDK, served over stdio by deno. The first run downloads
  # the npm packages.
  @server Path.expand("../../support/sdk_server.ts", __DIR__)
  @turn 30_000

  setup do
    deno =
      System.find_executable("deno") ||
        raise "the SDK tests need deno on PATH"

    dir = Path.join(System.tmp_dir!(), "pea_mcp_sdk_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)

    server =
      start_supervised!(
        {Stdio,
         id: "sdk",
         command: deno,
         args: ["run", "--allow-env", "--allow-read", @server],
         stderr: Path.join(dir, "stderr.log"),
         startup_timeout: 120_000}
      )

    %{client: Client.stdio(server, name: "sdk")}
  end

  test "discover", %{client: client} do
    assert {:ok, result} = Client.discover(client)
    assert result["supportedVersions"] == ["2026-07-28"]
    assert result["_meta"]["io.modelcontextprotocol/serverInfo"]["name"] == "pea-mcp-sdk-check"
  end

  test "lists and calls a tool", %{client: client} do
    assert {:ok, [tool]} = Client.list_tools(client)
    assert tool["name"] == "calc.add"

    assert {:ok, result} = Client.call_tool(client, tool, %{"a" => 2, "b" => 3})
    assert result["structuredContent"] == %{"sum" => 5}
    assert [%{"type" => "text", "text" => "2 + 3 = 5"}] = result["content"]
  end

  test "an unknown tool is a protocol error", %{client: client} do
    assert {:error, %Pea.MCP.Error{type: :invalid_params, message: "Tool nope not found"}} =
             Client.call_tool(client, %{"name" => "nope", "inputSchema" => %{}}, %{})
  end

  test "bad arguments are a tool error", %{client: client} do
    tool = %{"name" => "calc.add", "inputSchema" => %{}}

    assert {:ok,
            %{"isError" => true, "content" => [%{"text" => "Input validation error: " <> _}]}} =
             Client.call_tool(client, tool, %{"a" => "x"})
  end

  test "a codemode-style call gets structured content", %{client: client} do
    {:ok, [{Pea.MCP.Tool, opts}]} = Pea.MCP.tools(client)
    context = Context.new(tool_call_id: "c1", opts: opts)

    assert Pea.Tool.call(Pea.MCP.Tool, %{"a" => 2, "b" => 3}, context) == {:ok, %{"sum" => 5}}
  end

  test "a session calls the tool", %{client: client} do
    {:ok, tools} = Pea.MCP.tools(client)
    assert Enum.map(tools, &Pea.Tool.name/1) == ["mcp__sdk__calc_add"]

    model =
      Model.start([
        {:tool_call, "toolu_1", "mcp__sdk__calc_add", %{"a" => 20, "b" => 22}},
        {:text, "42."}
      ])

    {:ok, session} =
      Pea.start_session(model: model, tools: tools, storage: {Memory, Memory.new()})

    :ok = Pea.send(session, "What's 20 + 22?")
    assert_receive {:pea_session, ^session, {:turn_end, :stop}}, @turn

    assert_receive {:loopback_request, _first}
    assert_receive {:loopback_request, second}
    assert second.body =~ "20 + 22 = 42"
  end
end
