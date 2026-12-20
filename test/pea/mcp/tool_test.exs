defmodule Pea.MCP.ToolTest do
  use ExUnit.Case, async: true

  alias Pea.Content
  alias Pea.MCP.Client
  alias Pea.MCP.Test.Server
  alias Pea.Tool.Context

  @listed %{
    "name" => "weather.get",
    "inputSchema" => %{
      "type" => "object",
      "properties" => %{"city" => %{"type" => "string", "x-mcp-header" => "City"}}
    },
    "outputSchema" => %{
      "type" => "object",
      "properties" => %{"temp" => %{"type" => "number"}}
    }
  }

  # Lists @listed, then answers every call with `reply`.
  defp start(reply) do
    {:ok, url} = Server.start([{:result, %{"tools" => [@listed]}}, reply])
    {:ok, [{Pea.MCP.Tool, opts}]} = Pea.MCP.tools(Client.new(url, name: "w"))
    assert_receive {:sent, %{body: %{"method" => "tools/list"}}}
    Context.new(tool_call_id: "call_1", opts: opts)
  end

  defp run(reply, arguments \\ %{"city" => "Paris"}) do
    Pea.Tool.run(Pea.MCP.Tool, arguments, start(reply))
  end

  defp complete(fields), do: {:result, Map.put(fields, "resultType", "complete")}

  defp text(text), do: %{"type" => "text", "text" => text}

  test "sends tools/call with the server's own name and the arguments" do
    result = run(complete(%{"content" => [text("12°C")]}))

    assert result.tool_name == "mcp__w__weather_get"
    assert result.content == [Content.text("12°C")]
    refute result.error?

    assert_receive {:sent, sent}
    assert sent.body["params"]["name"] == "weather.get"
    assert sent.body["params"]["arguments"] == %{"city" => "Paris"}
    assert sent.headers["mcp-param-city"] == "Paris"
  end

  test "an image becomes an image block" do
    png = <<137, 80, 78, 71>>
    image = %{"type" => "image", "data" => Base.encode64(png), "mimeType" => "image/png"}

    assert run(complete(%{"content" => [image]})).content == [Content.image(png, "image/png")]
  end

  test "other blocks become text" do
    blocks = [
      %{"type" => "audio", "data" => Base.encode64(<<0, 1, 2, 3>>), "mimeType" => "audio/wav"},
      %{
        "type" => "resource_link",
        "uri" => "file:///src/main.rs",
        "name" => "main.rs",
        "description" => "Entry point"
      },
      %{"type" => "resource", "resource" => %{"uri" => "file:///a.txt", "text" => "hello"}},
      %{
        "type" => "resource",
        "resource" => %{
          "uri" => "file:///a.bin",
          "blob" => Base.encode64("xy"),
          "mimeType" => "application/octet-stream"
        }
      },
      %{"type" => "hologram"}
    ]

    assert Enum.map(run(complete(%{"content" => blocks})).content, & &1.text) == [
             "[audio audio/wav, 4 bytes]",
             "[resource main.rs: file:///src/main.rs]\nEntry point",
             "[resource file:///a.txt]\nhello",
             "[resource file:///a.bin, application/octet-stream, 2 bytes]",
             ~s([unsupported content type "hologram"])
           ]
  end

  test "an image that is not base64 becomes text" do
    image = %{"type" => "image", "data" => "not base64!", "mimeType" => "image/png"}

    assert [%Content.Text{text: "[image image/png, not valid base64]"}] =
             run(complete(%{"content" => [image]})).content
  end

  test "structured content with no content blocks becomes JSON text" do
    result = run(complete(%{"content" => [], "structuredContent" => %{"temp" => 12}}))
    assert result.content == [Content.text(~s({"temp":12}))]
  end

  test "isError is an error result" do
    result = run(complete(%{"isError" => true, "content" => [text("city not found")]}))

    assert result.error?
    assert result.content == [Content.text("city not found")]
  end

  test "an error the server sent is an error result" do
    result = run({:error, %{"code" => -32602, "message" => "Unknown tool"}})

    assert result.error?

    assert Pea.Message.text(result) ==
             "mcp__w__weather_get: the server returned error -32602: Unknown tool"
  end

  test "a protocol failure is an error result" do
    requests = %{"login" => %{"method" => "elicitation/create", "params" => %{}}}
    result = run({:result, %{"resultType" => "input_required", "inputRequests" => requests}})

    assert result.error?

    assert Pea.Message.text(result) ==
             "mcp__w__weather_get: the server asked for input pea_mcp does not provide"
  end

  describe "from a script" do
    test "gets structured content as data" do
      context =
        start(complete(%{"content" => [text("12°C")], "structuredContent" => %{"temp" => 12}}))

      assert Pea.Tool.call(Pea.MCP.Tool, %{"city" => "Paris"}, context) == {:ok, %{"temp" => 12}}
    end

    test "gets text without structured content" do
      context = start(complete(%{"content" => [text("12°C")]}))
      assert Pea.Tool.call(Pea.MCP.Tool, %{"city" => "Paris"}, context) == {:ok, "12°C"}
    end
  end
end
