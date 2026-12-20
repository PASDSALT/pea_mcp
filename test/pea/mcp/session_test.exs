defmodule Pea.MCP.SessionTest do
  use ExUnit.Case, async: true

  alias Pea.MCP.Client
  alias Pea.Storage.Memory
  alias Pea.MCP.Test.{Model, Server}

  @turn 5_000

  @listed %{
    "name" => "weather.get",
    "description" => "Current weather for a city",
    "inputSchema" => %{
      "type" => "object",
      "properties" => %{"city" => %{"type" => "string"}},
      "required" => ["city"]
    }
  }

  test "a session calls an MCP tool and the model sees its result" do
    {:ok, url} =
      Server.start([
        {:result, %{"tools" => [@listed]}},
        {:result,
         %{
           "resultType" => "complete",
           "content" => [%{"type" => "text", "text" => "12°C, light rain"}]
         }}
      ])

    {:ok, mcp_tools} = Pea.MCP.tools(Client.new(url, name: "w"))

    model =
      Model.start([
        {:tool_call, "toolu_1", "mcp__w__weather_get", %{"city" => "Paris"}},
        {:text, "It's 12°C and raining in Paris."}
      ])

    {:ok, session} =
      Pea.start_session(
        model: model,
        tools: mcp_tools,
        storage: {Memory, Memory.new()}
      )

    :ok = Pea.send(session, "What's the weather in Paris?")
    assert_receive {:pea_session, ^session, {:turn_end, :stop}}, @turn

    # The model was offered the tool under its prefixed name.
    assert_receive {:loopback_request, first}
    [offered] = JSON.decode!(first.body)["tools"]
    assert offered["name"] == "mcp__w__weather_get"
    assert offered["description"] == "Current weather for a city"
    assert offered["input_schema"] == @listed["inputSchema"]

    # The MCP server got the call under its own name.
    assert_receive {:sent, %{body: %{"method" => "tools/list"}}}
    assert_receive {:sent, %{body: %{"method" => "tools/call", "params" => params}}}
    assert params["name"] == "weather.get"
    assert params["arguments"] == %{"city" => "Paris"}

    # The model's second request carries the result.
    assert_receive {:loopback_request, second}
    assert second.body =~ "12°C, light rain"
  end
end
