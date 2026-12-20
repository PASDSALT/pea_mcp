defmodule Pea.MCP.Tool do
  @options [
    client: [type: {:struct, Pea.MCP.Client}, required: true, doc: "The server's client."],
    tool: [type: :map, required: true, doc: "The tool map from `tools/list`."],
    decl: [
      type: {:struct, Pea.API.ToolDecl},
      required: true,
      doc: "The declaration the model sees."
    ]
  ]

  @moduledoc """
  Runs one MCP server tool as a Pea tool.

  `Pea.MCP.tools/2` builds the `{Pea.MCP.Tool, opts}` pairs. `execute/2` sends a
  `tools/call` to the server and returns its content.

      {:ok, [tool | _rest]} = Pea.MCP.tools(client)
      Pea.Tool.name(tool)
      #=> "mcp__linear__get_attachment"

  ## Content

  Each block of the result's `content` becomes a `Pea.Content` block.

      %{"type" => "text", "text" => text}       # Pea.Content.text(text)
      %{"type" => "image", "data" => base64}    # Pea.Content.image(decoded, mime_type)
      %{"type" => "audio", ...}                 # text: "[audio audio/wav, 1024 bytes]"
      %{"type" => "resource_link", ...}         # text: "[resource main.rs: file:///src/main.rs]"
      %{"type" => "resource", "resource" => r}  # text: the uri, then r["text"]

  A result with `isError: true` is an error result. A result with no content and a
  `structuredContent` returns the structured content as JSON text.

  ## Codemode

  A script gets the result's `structuredContent` as data when it is an object.
  Otherwise it gets the text.

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  @behaviour Pea.Tool

  alias Pea.Content
  alias Pea.MCP.Client
  alias Pea.Tool.Context

  @impl Pea.Tool
  def spec(opts), do: Keyword.fetch!(opts, :decl)

  @impl Pea.Tool
  def options, do: @options

  @impl Pea.Tool
  def execution_mode, do: :parallel

  @doc """
  Calls the tool on its server and returns the result's content.
  """
  @impl Pea.Tool
  def execute(arguments, %Context{} = context) do
    client = Context.opt(context, :client, nil)
    tool = Context.opt(context, :tool, nil)
    name = Context.opt(context, :decl, nil).name

    case Client.call_tool(client, tool, arguments) do
      {:ok, result} ->
        answer(result, context.caller)

      {:error, %Pea.MCP.Error{code: code, message: message}} ->
        {:error, "#{name}: the server returned error #{code}: #{message}"}

      {:error, %Pea.Error{message: message}} ->
        {:error, "#{name}: #{message}"}
    end
  end

  defp answer(%{"isError" => true} = result, _caller), do: {:error, content(result)}

  defp answer(%{"structuredContent" => data}, :codemode) when is_map(data), do: {:ok, data}

  defp answer(result, _caller), do: {:ok, content(result)}

  defp content(%{"content" => [_ | _] = blocks}), do: Enum.map(blocks, &block/1)

  defp content(%{"structuredContent" => data}) when not is_nil(data),
    do: [Content.text(JSON.encode!(data))]

  defp content(_result), do: []

  defp block(%{"type" => "text", "text" => text}) when is_binary(text), do: Content.text(text)

  defp block(%{"type" => "image", "data" => data, "mimeType" => mime_type}) do
    case Base.decode64(data) do
      {:ok, image} -> Content.image(image, mime_type)
      :error -> Content.text("[image #{mime_type}, not valid base64]")
    end
  end

  defp block(%{"type" => "audio", "data" => data, "mimeType" => mime_type}),
    do: Content.text("[audio #{mime_type}, #{decoded_size(data)} bytes]")

  defp block(%{"type" => "resource_link", "uri" => uri} = link) do
    text = "[resource #{link["name"] || uri}: #{uri}]"
    Content.text(if link["description"], do: text <> "\n" <> link["description"], else: text)
  end

  defp block(%{"type" => "resource", "resource" => %{"uri" => uri, "text" => text}}),
    do: Content.text("[resource #{uri}]\n" <> text)

  defp block(%{"type" => "resource", "resource" => %{"uri" => uri, "blob" => blob} = resource}),
    do:
      Content.text(
        "[resource #{uri}, #{resource["mimeType"] || "binary"}, #{decoded_size(blob)} bytes]"
      )

  defp block(%{"type" => type}), do: Content.text("[unsupported content type #{inspect(type)}]")
  defp block(_block), do: Content.text("[unsupported content]")

  defp decoded_size(data) do
    case Base.decode64(data) do
      {:ok, decoded} -> byte_size(decoded)
      :error -> 0
    end
  end
end
