defmodule Pea.MCPTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Pea.MCP.Client
  alias Pea.MCP.Test.Server

  defp tools(listed, opts \\ []) do
    {:ok, url} = Server.start([{:result, %{"tools" => listed}}])

    Pea.MCP.tools(
      Client.new(url, name: Keyword.get(opts, :name, "my_server")),
      Keyword.delete(opts, :name)
    )
  end

  defp tool(name, fields \\ %{}),
    do: Map.merge(%{"name" => name, "inputSchema" => %{"type" => "object"}}, fields)

  test "names each tool mcp__<server>__<tool>" do
    assert {:ok, tools} = tools([tool("my_tool"), tool("admin.users.list")])

    assert Enum.map(tools, &Pea.Tool.name/1) ==
             ["mcp__my_server__my_tool", "mcp__my_server__admin_users_list"]
  end

  test "each tool carries the client, the listed tool and its declaration" do
    listed = tool("t", %{"description" => "Does t"})
    assert {:ok, [{Pea.MCP.Tool, opts}]} = tools([listed])

    assert %Client{name: "my_server"} = opts[:client]
    assert opts[:tool] == listed

    assert opts[:decl] == %Pea.API.ToolDecl{
             name: "mcp__my_server__t",
             description: "Does t",
             input_schema: %{"type" => "object"},
             output_schema: nil
           }
  end

  test "the description falls back to the title, then to empty" do
    assert {:ok, [titled, bare]} = tools([tool("a", %{"title" => "Tool A"}), tool("b")])
    assert Pea.Tool.spec(titled).description == "Tool A"
    assert Pea.Tool.spec(bare).description == ""
  end

  test "keeps an output schema only when it describes an object" do
    object = %{"type" => "object", "properties" => %{"n" => %{"type" => "integer"}}}

    assert {:ok, [with_object, with_array]} =
             tools([
               tool("a", %{"outputSchema" => object}),
               tool("b", %{"outputSchema" => %{"type" => "array"}})
             ])

    assert Pea.Tool.spec(with_object).output_schema == object
    assert Pea.Tool.spec(with_array).output_schema == nil
  end

  test "leaves out a name that is too long or has other characters" do
    long = String.duplicate("x", 64 - byte_size("mcp__my_server__") + 1)

    log =
      capture_log(fn ->
        assert {:ok, [kept]} = tools([tool("ok"), tool(long), tool("has space")])
        assert Pea.Tool.name(kept) == "mcp__my_server__ok"
      end)

    assert log =~ ~s(leaving out MCP tool "#{long}")
    assert log =~ ~s(leaving out MCP tool "has space")
  end

  test "keeps a name of exactly 64 characters" do
    exact = String.duplicate("x", 64 - byte_size("mcp__my_server__"))
    assert {:ok, [_tool]} = tools([tool(exact)])
  end

  test "leaves out a tool whose name is taken once dots are rewritten" do
    log =
      capture_log(fn ->
        assert {:ok, [kept]} = tools([tool("a.b"), tool("a_b")])
        assert Keyword.fetch!(elem(kept, 1), :tool)["name"] == "a.b"
      end)

    assert log =~ ~s(leaving out MCP tool "a_b": "mcp__my_server__a_b" is taken)
  end

  test "passes :codemode to each tool" do
    assert {:ok, [{Pea.MCP.Tool, opts}]} = tools([tool("t")], codemode: :on)
    assert opts[:codemode] == :on
  end

  test "returns the client's error" do
    {:ok, url} = Server.start([{:error, %{"code" => -32603, "message" => "boom"}}])

    assert {:error, %Pea.MCP.Error{type: :internal_error}} =
             Pea.MCP.tools(Client.new(url, name: "s"))
  end
end
