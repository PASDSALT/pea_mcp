defmodule Pea.MCP.LinearTest do
  use ExUnit.Case, async: true

  alias Pea.MCP.Client
  alias Pea.Storage.Memory
  alias Pea.MCP.Test.Model

  @moduletag :external

  @turn 30_000

  setup_all do
    token =
      System.get_env("LINEAR_API_KEY") ||
        raise "the Linear tests need LINEAR_API_KEY"

    client =
      Client.new("https://mcp.linear.app/mcp/readonly",
        name: "linear",
        headers: [{"authorization", "Bearer " <> token}],
        http_opts: [receive_timeout: 30_000]
      )

    %{client: client}
  end

  test "discover", %{client: client} do
    assert {:ok, result} = Client.discover(client)
    assert "2026-07-28" in result["supportedVersions"]
    assert Map.has_key?(result["capabilities"], "tools")
  end

  test "every listed tool is usable", %{client: client} do
    {:ok, listed} = Client.list_tools(client)
    {:ok, tools} = Pea.MCP.tools(client)

    assert listed != []
    assert length(tools) == length(listed)
    assert "mcp__linear__list_teams" in Enum.map(tools, &Pea.Tool.name/1)
  end

  test "a session calls list_teams", %{client: client} do
    {:ok, tools} = Pea.MCP.tools(client)

    model =
      Model.start([
        {:tool_call, "toolu_1", "mcp__linear__list_teams", %{"limit" => 1}},
        {:text, "Done."}
      ])

    {:ok, session} =
      Pea.start_session(
        model: model,
        tools: tools,
        storage: {Memory, Memory.new()}
      )

    :ok = Pea.send(session, "List one team.")
    assert_receive {:pea_session, ^session, {:turn_end, :stop}}, @turn

    assert_receive {:loopback_request, _first}
    assert_receive {:loopback_request, second}

    [result] =
      for %{"content" => content} <- JSON.decode!(second.body)["messages"],
          is_list(content),
          %{"type" => "tool_result"} = block <- content,
          do: block

    refute result["is_error"]
    assert JSON.encode!(result["content"]) =~ "teams"
  end
end
