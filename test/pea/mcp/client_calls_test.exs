defmodule Pea.MCP.ClientCallsTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Pea.MCP.Client
  alias Pea.MCP.Test.Server

  defp result(result), do: {:result, result}
  defp error(code, message), do: {:error, %{"code" => code, "message" => message}}

  defp replying(replies, opts \\ []) do
    {:ok, url} = Server.start(replies)
    Client.new(url, Keyword.put_new(opts, :name, "test"))
  end

  defp sent do
    assert_receive {:sent, request}
    request
  end

  defp tool(name, input_schema \\ %{"type" => "object"}),
    do: %{"name" => name, "inputSchema" => input_schema}

  describe "request/4" do
    test "carries the client's client_info" do
      client = replying([result(%{})], client_info: %{"name" => "plant", "version" => "2.0"})

      assert {:ok, %{}} = Client.request(client, "tools/list")

      assert sent().body["params"]["_meta"]["io.modelcontextprotocol/clientInfo"] ==
               %{"name" => "plant", "version" => "2.0"}
    end
  end

  describe "discover/1" do
    test "returns the discover result" do
      discovered = %{
        "resultType" => "complete",
        "supportedVersions" => ["2025-11-25", "2026-07-28"],
        "capabilities" => %{"tools" => %{}}
      }

      client = replying([result(discovered)])

      assert Client.discover(client) == {:ok, discovered}
      assert sent().body["method"] == "server/discover"
    end

    test "refuses a server without 2026-07-28" do
      client = replying([result(%{"supportedVersions" => ["2025-11-25"], "capabilities" => %{}})])

      assert {:error, %Pea.Error{type: :protocol, message: message}} = Client.discover(client)
      assert message == ~s(the server supports ["2025-11-25"], not "2026-07-28")
    end

    test "refuses an input_required result" do
      client = replying([result(%{"resultType" => "input_required", "requestState" => "s"})])
      assert {:error, %Pea.Error{type: :protocol}} = Client.discover(client)
    end

    test "returns an error the server sent" do
      client = replying([error(-32022, "Unsupported protocol version")])

      assert {:error, %Pea.MCP.Error{type: :unsupported_protocol_version}} =
               Client.discover(client)
    end
  end

  describe "list_tools/1" do
    test "follows nextCursor across pages" do
      client =
        replying([
          result(%{"tools" => [tool("a")], "nextCursor" => "page-2"}),
          result(%{"tools" => [tool("b")], "nextCursor" => "page-3"}),
          result(%{"tools" => [tool("c")]})
        ])

      assert {:ok, tools} = Client.list_tools(client)
      assert Enum.map(tools, & &1["name"]) == ["a", "b", "c"]

      assert sent().body["params"]["cursor"] == nil
      assert sent().body["params"]["cursor"] == "page-2"
      assert sent().body["params"]["cursor"] == "page-3"
    end

    test "leaves out tools it cannot use and logs why" do
      bad_header = %{
        "type" => "object",
        "properties" => %{"n" => %{"type" => "number", "x-mcp-header" => "N"}}
      }

      tools = [
        tool("good"),
        tool("bad_header", bad_header),
        tool("bad_input", %{"type" => "nope"}),
        Map.put(tool("bad_output"), "outputSchema", %{"$ref" => "https://example.com/s.json"}),
        %{"name" => "no_schema"},
        %{"inputSchema" => %{}}
      ]

      client = replying([result(%{"tools" => tools})])

      log =
        capture_log(fn ->
          assert {:ok, [%{"name" => "good"}]} = Client.list_tools(client)
        end)

      assert log =~ ~s(leaving out MCP tool "bad_header": x-mcp-header "N")
      assert log =~ ~s(leaving out MCP tool "bad_input": JSV cannot build its inputSchema)
      assert log =~ ~s(leaving out MCP tool "bad_output": JSV cannot build its outputSchema)
      assert log =~ ~s(leaving out MCP tool "no_schema")
      assert log =~ ~s(leaving out MCP tool nil)
    end

    test "refuses a cursor sent twice" do
      client = replying([result(%{"tools" => [], "nextCursor" => "again"})])

      assert {:error,
              %Pea.Error{type: :protocol, message: ~s(the server sent cursor "again" twice)}} =
               Client.list_tools(client)
    end

    test "refuses a result without tools" do
      client = replying([result(%{"resultType" => "complete"})])
      assert {:error, %Pea.Error{type: :protocol}} = Client.list_tools(client)
    end
  end

  describe "call_tool/3" do
    test "sends the name, the arguments and the marked headers" do
      schema = %{
        "type" => "object",
        "properties" => %{"region" => %{"type" => "string", "x-mcp-header" => "Region"}}
      }

      complete = %{"resultType" => "complete", "content" => [%{"type" => "text", "text" => "ok"}]}
      client = replying([result(complete)])

      assert Client.call_tool(client, tool("execute_sql", schema), %{"region" => "us-west1"}) ==
               {:ok, complete}

      sent = sent()
      assert sent.body["method"] == "tools/call"
      assert sent.body["params"]["name"] == "execute_sql"
      assert sent.body["params"]["arguments"] == %{"region" => "us-west1"}
      assert sent.headers["mcp-name"] == "execute_sql"
      assert sent.headers["mcp-param-region"] == "us-west1"
    end

    test "sends the request again with the requestState" do
      client =
        replying([
          result(%{"resultType" => "input_required", "requestState" => "state-1"}),
          result(%{"resultType" => "complete", "content" => []})
        ])

      assert {:ok, %{"content" => []}} = Client.call_tool(client, tool("t"), %{"a" => 1})

      first = sent().body
      second = sent().body
      assert first["params"]["requestState"] == nil
      assert second["params"]["requestState"] == "state-1"
      assert second["params"]["arguments"] == %{"a" => 1}
      assert first["id"] != second["id"]
    end

    test "gives up after the retries" do
      client = replying([result(%{"resultType" => "input_required", "requestState" => "s"})])

      assert {:error, %Pea.Error{type: :protocol, message: "the server asked for input 4 times"}} =
               Client.call_tool(client, tool("t"), %{})

      for _ <- 1..4, do: sent()
      refute_receive {:sent, _request}
    end

    test "refuses inputRequests" do
      requests = %{"login" => %{"method" => "elicitation/create", "params" => %{}}}

      client =
        replying([result(%{"resultType" => "input_required", "inputRequests" => requests})])

      assert {:error,
              %Pea.Error{
                type: :protocol,
                message: "the server asked for input pea_mcp does not provide"
              }} =
               Client.call_tool(client, tool("t"), %{})
    end

    test "returns an error the server sent" do
      client = replying([error(-32602, "Unknown tool: t")])

      assert {:error, %Pea.MCP.Error{type: :invalid_params}} =
               Client.call_tool(client, tool("t"), %{})
    end

    test "returns an isError result as a result" do
      failed = %{"resultType" => "complete", "isError" => true, "content" => []}
      client = replying([result(failed)])

      assert Client.call_tool(client, tool("t"), %{}) == {:ok, failed}
    end
  end
end
