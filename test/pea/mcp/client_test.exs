defmodule Pea.MCP.ClientTest do
  use ExUnit.Case, async: true

  alias Pea.MCP.Client

  doctest Client

  test "defaults" do
    assert %Client{
             transport: {:http, "http://127.0.0.1:4000/mcp"},
             name: "local",
             headers: [],
             http_opts: [],
             client_info: nil
           } = Client.new("http://127.0.0.1:4000/mcp", name: "local")
  end

  test "refuses unknown options" do
    assert_raise NimbleOptions.ValidationError, fn ->
      Client.new("https://a.example/mcp", name: "a", nope: 1)
    end
  end

  test "refuses a URL without a host" do
    assert_raise ArgumentError, fn -> Client.new("https:///mcp", name: "a") end
  end

  test "requires a name" do
    assert_raise NimbleOptions.ValidationError, fn -> Client.new("https://a.example/mcp") end
  end

  for name <- ["my server", "a.b", "", "ünïcode"] do
    test "refuses the name #{inspect(name)}" do
      assert_raise NimbleOptions.ValidationError, fn ->
        Client.new("https://a.example/mcp", name: unquote(name))
      end
    end
  end
end
