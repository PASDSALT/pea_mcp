defmodule Pea.MCP.MessageTest do
  use ExUnit.Case, async: true

  alias Pea.MCP.Message

  doctest Message

  describe "request/3" do
    test "the protocol fields win over the same keys in params" do
      params = %{"_meta" => %{"io.modelcontextprotocol/protocolVersion" => "2025-11-25"}}

      assert Message.request("tools/list", params)["params"]["_meta"][
               "io.modelcontextprotocol/protocolVersion"
             ] == "2026-07-28"
    end

    test "each request gets a fresh id" do
      assert Message.request("tools/list")["id"] != Message.request("tools/list")["id"]
    end

    test "round-trips through JSON" do
      request = Message.request("tools/list", %{"cursor" => "c1"}, id: 7)
      assert request |> JSON.encode!() |> JSON.decode!() == request
    end
  end

  describe "decode/1" do
    test "a string id" do
      assert Message.decode(%{"jsonrpc" => "2.0", "id" => "a", "result" => %{}}) ==
               {:ok, {:result, "a", %{}}}
    end

    test "an error with a null id, for a request the server could not read" do
      assert {:ok, {:error, nil, %Pea.MCP.Error{type: :parse_error}}} =
               Message.decode(
                 ~s({"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}})
               )
    end

    test "an error keeps its data" do
      json =
        ~s({"jsonrpc":"2.0","id":1,"error":{"code":-32022,"message":"Unsupported protocol version",) <>
          ~s("data":{"supported":["2025-11-25"],"requested":"2026-07-28"}}})

      assert {:ok, {:error, 1, error}} = Message.decode(json)
      assert error.type == :unsupported_protocol_version
      assert error.data == %{"supported" => ["2025-11-25"], "requested" => "2026-07-28"}
    end

    test "a notification without params" do
      assert Message.decode(%{"jsonrpc" => "2.0", "method" => "notifications/tools/list_changed"}) ==
               {:ok, {:notification, "notifications/tools/list_changed", %{}}}
    end

    for {name, message} <- [
          {"another JSON-RPC version", %{"jsonrpc" => "1.0", "id" => 1, "result" => %{}}},
          {"a result that is not an object", %{"jsonrpc" => "2.0", "id" => 1, "result" => [1]}},
          {"a result without an id", %{"jsonrpc" => "2.0", "result" => %{}}},
          {"a result with a null id", %{"jsonrpc" => "2.0", "id" => nil, "result" => %{}}},
          {"an error with an object id",
           %{"jsonrpc" => "2.0", "id" => %{}, "error" => %{"code" => 1, "message" => "x"}}},
          {"an error without a message",
           %{"jsonrpc" => "2.0", "id" => 1, "error" => %{"code" => 1}}},
          {"notification params that are not an object",
           %{"jsonrpc" => "2.0", "method" => "m", "params" => [1]}},
          {"a JSON array", "[]"}
        ] do
      test "refuses #{name}" do
        assert {:error, %Pea.Error{type: :protocol}} =
                 Message.decode(unquote(Macro.escape(message)))
      end
    end
  end
end
