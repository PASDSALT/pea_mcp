defmodule Pea.MCP.HTTP do
  @moduledoc """
  Sends one JSON-RPC request to an MCP server over Streamable HTTP.

  `request/3` sends the request as a POST and returns the matching response.

      client = Pea.MCP.Client.new("https://mcp.example.com/mcp", name: "example")
      request = Pea.MCP.Message.request("server/discover")

      {:ok, result} = Pea.MCP.HTTP.request(client, request)
      # result: %{"resultType" => "complete", "supportedVersions" => ["2026-07-28"], ...}

  ## Headers

  Every request carries `content-type`, `accept`, `mcp-protocol-version` and
  `mcp-method`. A `tools/call` or `prompts/get` carries `mcp-name` with `params.name`.
  A `resources/read` carries `mcp-name` with `params.uri`. The client's `:headers`
  come last.

  ## Responses

  The server replies with one JSON object or an SSE stream. On a stream, the
  notifications before the response are skipped.

      {:ok, result}                          # a result response
      {:error, %Pea.MCP.Error{}}             # an error response, at any HTTP status
      {:error, %Pea.Error{type: :http}}      # a failure status without a JSON-RPC error
      {:error, %Pea.Error{type: :protocol}}  # a reply that does not decode, or has no response
      {:error, %Pea.Error{type: :transport}} # the connection failed
  """

  alias Pea.API.HTTP, as: Transport
  alias Pea.API.SSE.Decoder
  alias Pea.MCP.{Client, Headers, Message}

  @json "application/json"
  @sse "text/event-stream"

  @doc """
  Sends `request` to the client's endpoint and returns the result.

  `request` is a map from `Pea.MCP.Message.request/3`.

  ## Options

    * `:headers` - more headers for this request, such as the ones from
      `Pea.MCP.Headers.param_headers/2`. Defaults to `[]`.
  """
  @spec request(Client.t(), Message.request(), keyword()) ::
          {:ok, map()} | {:error, Pea.MCP.Error.t() | Pea.Error.t()}
  def request(%Client{transport: {:http, url}} = client, %{"id" => id} = request, opts \\ []) do
    http_request = %{
      url: url,
      headers: headers(request) ++ Keyword.get(opts, :headers, []) ++ client.headers,
      body: JSON.encode!(request)
    }

    acc = %{
      id: id,
      status: nil,
      kind: nil,
      body: [],
      decoder: Decoder.new(),
      reply: nil
    }

    case Transport.stream(http_request, client.http_opts, acc, &chunk/2) do
      {:ok, acc} -> finish(acc)
      {:error, error, _acc} -> {:error, error}
    end
  end

  defp headers(%{"method" => method, "params" => params}) do
    [
      {"content-type", @json},
      {"accept", "#{@json}, #{@sse}"},
      {"mcp-protocol-version", params["_meta"]["io.modelcontextprotocol/protocolVersion"]},
      {"mcp-method", method}
    ] ++ name(method, params)
  end

  defp name(method, %{"name" => name})
       when method in ["tools/call", "prompts/get"] and is_binary(name),
       do: [{"mcp-name", Headers.value(name)}]

  defp name("resources/read", %{"uri" => uri}) when is_binary(uri),
    do: [{"mcp-name", Headers.value(uri)}]

  defp name(_method, _params), do: []

  defp chunk({:status, status}, acc), do: {:cont, %{acc | status: status}}

  defp chunk({:headers, headers}, acc), do: {:cont, %{acc | kind: kind(acc.status, headers)}}

  defp chunk({:data, data}, %{kind: :sse} = acc) do
    case Decoder.decode(acc.decoder, data) do
      {:ok, events, decoder} -> events(events, %{acc | decoder: decoder})
      {:error, error, [], decoder} -> {:halt, %{acc | decoder: decoder, reply: {:error, error}}}
    end
  end

  defp chunk({:data, data}, acc), do: {:cont, %{acc | body: [acc.body, data]}}

  # A failure status is read as a body, whatever its content type.
  defp kind(status, headers) when status in 200..299 do
    case List.keyfind(headers, "content-type", 0) do
      {_name, type} -> content_kind(type)
      nil -> :other
    end
  end

  defp kind(_status, _headers), do: :other

  defp content_kind(type) do
    case type |> String.split(";") |> hd() |> String.trim() |> String.downcase() do
      @json -> :json
      @sse -> :sse
      _other -> :other
    end
  end

  defp events([], acc), do: {:cont, acc}

  defp events([event | rest], acc) do
    case reply(event.data, acc.id) do
      :skip -> events(rest, acc)
      reply -> {:halt, %{acc | reply: reply}}
    end
  end

  # One message from the stream: the response, or `:skip` for anything before it.
  defp reply(data, id) do
    case Message.decode(data) do
      {:ok, {:notification, _method, _params}} -> :skip
      {:ok, {:result, ^id, result}} -> {:ok, result}
      {:ok, {:error, reply_id, error}} when reply_id in [id, nil] -> {:error, error}
      {:ok, _other} -> :skip
      {:error, error} -> {:error, error}
    end
  end

  defp finish(%{reply: reply}) when reply != nil, do: reply

  defp finish(%{kind: :sse} = acc) do
    {events, _decoder} = Decoder.flush(acc.decoder)

    case events(events, acc) do
      {:halt, %{reply: reply}} -> reply
      {:cont, _acc} -> protocol_error("the stream ended without a response", %{id: acc.id})
    end
  end

  defp finish(%{kind: :json} = acc) do
    body = IO.iodata_to_binary(acc.body)

    case Message.decode(body) do
      {:ok, {:result, id, result}} when id == acc.id ->
        {:ok, result}

      {:ok, {:error, id, error}} when id in [acc.id, nil] ->
        {:error, error}

      {:ok, _other} ->
        protocol_error("the reply is not the response to request #{inspect(acc.id)}", %{
          body: body
        })

      {:error, error} ->
        {:error, error}
    end
  end

  defp finish(%{status: status}) when status in 200..299,
    do: protocol_error("the reply is neither JSON nor an event stream", %{status: status})

  defp finish(%{status: status} = acc) do
    body = IO.iodata_to_binary(acc.body)

    case Message.decode(body) do
      {:ok, {:error, _id, error}} ->
        {:error, error}

      _other ->
        {:error,
         Pea.Error.new(:http,
           status: status,
           message: "the server replied #{status}",
           detail: %{body: body}
         )}
    end
  end

  defp protocol_error(message, detail),
    do: {:error, Pea.Error.new(:protocol, message: message, detail: detail)}
end
