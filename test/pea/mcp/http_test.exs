defmodule Pea.MCP.HTTPTest do
  use ExUnit.Case, async: true

  alias Pea.API.LoopbackServer
  alias Pea.MCP.{Client, HTTP, Message}

  defp serve(opts) do
    {:ok, server} = LoopbackServer.start(opts)

    Client.new(server.base_url <> "/mcp",
      name: "test",
      headers: [{"authorization", "Bearer t0k"}]
    )
  end

  defp json(status \\ 200, body),
    do: [status: status, content_type: "application/json", body: body]

  defp result(id, result), do: JSON.encode!(%{"jsonrpc" => "2.0", "id" => id, "result" => result})

  defp sse(messages, opts \\ []) do
    body = Enum.map_join(messages, &"event: message\ndata: #{JSON.encode!(&1)}\n\n")
    [script: LoopbackServer.sse(body, opts)]
  end

  defp sent do
    assert_receive {:loopback_request, request}
    request
  end

  defp header(request, name) do
    case List.keyfind(request.headers, name, 0) do
      {_name, value} -> value
      nil -> nil
    end
  end

  describe "the request" do
    test "is a POST of the encoded request with the standard headers" do
      client = serve(json(result(1, %{"resultType" => "complete"})))
      request = Message.request("server/discover", %{}, id: 1)

      assert {:ok, %{"resultType" => "complete"}} = HTTP.request(client, request)

      sent = sent()
      assert sent.method == "POST"
      assert sent.path == "/mcp"
      assert JSON.decode!(sent.body) == request
      assert header(sent, "content-type") == "application/json"
      assert header(sent, "accept") == "application/json, text/event-stream"
      assert header(sent, "mcp-protocol-version") == "2026-07-28"
      assert header(sent, "mcp-method") == "server/discover"
      assert header(sent, "mcp-name") == nil
      assert header(sent, "authorization") == "Bearer t0k"
    end

    test "a tools/call names the tool and carries extra headers" do
      client = serve(json(result(2, %{"content" => []})))

      request =
        Message.request("tools/call", %{"name" => "execute_sql", "arguments" => %{}}, id: 2)

      assert {:ok, _result} =
               HTTP.request(client, request, headers: [{"mcp-param-region", "us-west1"}])

      sent = sent()
      assert header(sent, "mcp-name") == "execute_sql"
      assert header(sent, "mcp-param-region") == "us-west1"
    end

    test "a name outside printable ASCII is Base64 encoded" do
      client = serve(json(result(3, %{})))
      request = Message.request("prompts/get", %{"name" => "résumé"}, id: 3)

      assert {:ok, _result} = HTTP.request(client, request)
      assert header(sent(), "mcp-name") == "=?base64?csOpc3Vtw6k=?="
    end

    test "a resources/read names the uri" do
      client = serve(json(result(4, %{})))
      request = Message.request("resources/read", %{"uri" => "file:///a/b.txt"}, id: 4)

      assert {:ok, _result} = HTTP.request(client, request)
      assert header(sent(), "mcp-name") == "file:///a/b.txt"
    end
  end

  describe "an event stream" do
    test "skips notifications and returns the response" do
      client =
        serve(
          sse(
            [
              %{
                "jsonrpc" => "2.0",
                "method" => "notifications/progress",
                "params" => %{"progress" => 1}
              },
              %{
                "jsonrpc" => "2.0",
                "id" => 5,
                "result" => %{"content" => [], "resultType" => "complete"}
              }
            ],
            chunk_size: 7
          )
        )

      assert HTTP.request(client, Message.request("tools/call", %{"name" => "t"}, id: 5)) ==
               {:ok, %{"content" => [], "resultType" => "complete"}}
    end

    test "skips comments" do
      body = ":\n\ndata: #{result(6, %{"ok" => true})}\n\n"
      client = serve(script: LoopbackServer.sse(body))

      assert HTTP.request(client, Message.request("tools/list", %{}, id: 6)) ==
               {:ok, %{"ok" => true}}
    end

    test "returns an error response" do
      error = %{"code" => -32602, "message" => "Unknown tool: t"}
      client = serve(sse([%{"jsonrpc" => "2.0", "id" => 7, "error" => error}]))

      assert {:error, %Pea.MCP.Error{type: :invalid_params, message: "Unknown tool: t"}} =
               HTTP.request(client, Message.request("tools/call", %{"name" => "t"}, id: 7))
    end

    test "a response without its trailing blank line still counts" do
      client = serve(script: LoopbackServer.sse("data: #{result(8, %{})}"))
      assert HTTP.request(client, Message.request("tools/list", %{}, id: 8)) == {:ok, %{}}
    end

    test "a stream that ends without a response is a protocol error" do
      client = serve(sse([%{"jsonrpc" => "2.0", "id" => 99, "result" => %{}}]))

      assert {:error, %Pea.Error{type: :protocol, message: "the stream ended without a response"}} =
               HTTP.request(client, Message.request("tools/list", %{}, id: 9))
    end
  end

  describe "a JSON reply" do
    test "for another request is a protocol error" do
      client = serve(json(result(99, %{})))

      assert {:error, %Pea.Error{type: :protocol}} =
               HTTP.request(client, Message.request("tools/list", %{}, id: 10))
    end

    test "that is not JSON-RPC is a protocol error" do
      client = serve(json("{}"))

      assert {:error, %Pea.Error{type: :protocol}} =
               HTTP.request(client, Message.request("tools/list", %{}, id: 11))
    end
  end

  describe "a failure status" do
    test "with a JSON-RPC error returns that error" do
      body =
        JSON.encode!(%{
          "jsonrpc" => "2.0",
          "id" => 12,
          "error" => %{
            "code" => -32022,
            "message" => "Unsupported protocol version",
            "data" => %{"supported" => ["2025-11-25"], "requested" => "2026-07-28"}
          }
        })

      client = serve(json(400, body))

      assert {:error,
              %Pea.MCP.Error{
                type: :unsupported_protocol_version,
                data: %{"supported" => ["2025-11-25"]}
              }} =
               HTTP.request(client, Message.request("tools/list", %{}, id: 12))
    end

    test "without one is an HTTP error" do
      client = serve(json(401, ""))

      assert {:error, %Pea.Error{type: :http, status: 401}} =
               HTTP.request(client, Message.request("tools/list", %{}, id: 13))
    end
  end

  test "a reply of another content type is a protocol error" do
    client = serve(status: 200, content_type: "text/plain", body: "hello")

    assert {:error, %Pea.Error{type: :protocol}} =
             HTTP.request(client, Message.request("tools/list", %{}, id: 14))
  end

  test "a refused connection is a transport error" do
    client = Client.new("http://127.0.0.1:#{LoopbackServer.unused_port()}/mcp", name: "test")

    assert {:error, %Pea.Error{type: :transport}} =
             HTTP.request(client, Message.request("tools/list", %{}, id: 15))
  end
end
