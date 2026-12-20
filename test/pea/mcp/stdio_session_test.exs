defmodule Pea.MCP.StdioSessionTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Pea.MCP.{Client, Stdio}
  alias Pea.MCP.Test.Model
  alias Pea.Storage.Memory

  @server Path.expand("../../support/stdio_server.exs", __DIR__)
  @turn 10_000

  @weather %{
    "name" => "weather.get",
    "description" => "Current weather for a city",
    "inputSchema" => %{
      "type" => "object",
      "properties" => %{"city" => %{"type" => "string"}},
      "required" => ["city"]
    }
  }

  setup do
    dir =
      Path.join(System.tmp_dir!(), "pea_mcp_stdio_session_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir, log: Path.join(dir, "received.log")}
  end

  defp client(context, script, opts \\ []) do
    start_supervised!(
      {Stdio,
       id: "weather",
       command: "elixir",
       args: [@server],
       env: [{"MCP_TEST_SCRIPT", JSON.encode!(script)}, {"MCP_TEST_LOG", context.log}],
       stderr: Path.join(context.dir, "stderr.log")}
    )
    |> Client.stdio(Keyword.put_new(opts, :name, "w"))
  end

  defp received(context) do
    context.log
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.reject(&String.starts_with?(&1, "pid "))
    |> Enum.map(&JSON.decode!/1)
  end

  test "a session calls a tool on a stdio server", context do
    client =
      client(context, %{
        "tools/list" => %{"result" => %{"tools" => [@weather]}},
        "tools/call:weather.get" => %{
          "result" => %{
            "resultType" => "complete",
            "content" => [%{"type" => "text", "text" => "12°C, light rain"}]
          }
        }
      })

    {:ok, mcp_tools} = Pea.MCP.tools(client)

    model =
      Model.start([
        {:tool_call, "toolu_1", "mcp__w__weather_get", %{"city" => "Paris"}},
        {:text, "It's 12°C and raining in Paris."}
      ])

    {:ok, session} =
      Pea.start_session(model: model, tools: mcp_tools, storage: {Memory, Memory.new()})

    :ok = Pea.send(session, "What's the weather in Paris?")
    assert_receive {:pea_session, ^session, {:turn_end, :stop}}, @turn

    assert [%{"method" => "server/discover"}, %{"method" => "tools/list"}, call] =
             received(context)

    assert call["method"] == "tools/call"
    assert call["params"]["name"] == "weather.get"
    assert call["params"]["arguments"] == %{"city" => "Paris"}

    assert_receive {:loopback_request, _first}
    assert_receive {:loopback_request, second}
    assert second.body =~ "12°C, light rain"
  end

  test "x-mcp-header annotations are ignored", context do
    tool =
      put_in(@weather, ["inputSchema", "properties", "city"], %{
        "type" => "number",
        "x-mcp-header" => "City"
      })

    client = client(context, %{"tools/list" => %{"result" => %{"tools" => [tool]}}})

    log = capture_log(fn -> assert {:ok, [_tool]} = Pea.MCP.tools(client) end)
    refute log =~ "leaving out"
  end

  test "requests carry the client's client_info", context do
    client = client(context, %{}, client_info: %{"name" => "plant", "version" => "2.0"})

    assert {:ok, _result} = Client.request(client, "tools/list")

    assert %{"params" => %{"_meta" => %{"io.modelcontextprotocol/clientInfo" => info}}} =
             List.last(received(context))

    assert info == %{"name" => "plant", "version" => "2.0"}
  end

  test "the client's timeout applies", context do
    client = client(context, %{"tools/list" => %{"silent" => true}}, timeout: 300)

    assert {:error,
            %Pea.Error{type: :timeout, message: "the MCP server did not reply within 300 ms"}} =
             Client.request(client, "tools/list")
  end
end
