defmodule Pea.MCP.Message do
  @moduledoc """
  Builds JSON-RPC requests and decodes the messages an MCP server sends.

  `request/3` returns a map with the `_meta` fields every request carries. Encode
  it with `JSON.encode!/1` to send it.

      iex> Pea.MCP.Message.request("tools/list", %{}, id: 1)
      %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "tools/list",
        "params" => %{
          "_meta" => %{
            "io.modelcontextprotocol/protocolVersion" => "2026-07-28",
            "io.modelcontextprotocol/clientCapabilities" => %{},
            "io.modelcontextprotocol/clientInfo" => %{"name" => "pea_mcp", "version" => "0.2.0"}
          }
        }
      }

  `decode/1` takes a JSON string or a decoded map.

      iex> Pea.MCP.Message.decode(~s({"jsonrpc":"2.0","id":1,"result":{"resultType":"complete","tools":[]}}))
      {:ok, {:result, 1, %{"resultType" => "complete", "tools" => []}}}

  ## Protocol version

  Every request names protocol version `"2026-07-28"`.

      iex> Pea.MCP.Message.protocol_version()
      "2026-07-28"
  """

  @protocol_version "2026-07-28"
  @client_info %{"name" => "pea_mcp", "version" => Mix.Project.config()[:version]}

  defguardp is_id(id) when is_binary(id) or is_integer(id)

  @typedoc "A JSON-RPC request id."
  @type id :: String.t() | integer()

  @typedoc "A JSON-RPC request, ready for `JSON.encode!/1`."
  @type request :: %{required(String.t()) => term()}

  @typedoc """
  A decoded server message

      {:result, id, result}       # a result response; result is a map
      {:error, id, error}         # an error response; id is nil when the server could not read it
      {:notification, method, params}
  """
  @type t ::
          {:result, id(), map()}
          | {:error, id() | nil, Pea.MCP.Error.t()}
          | {:notification, String.t(), map()}

  @doc """
  Returns the protocol version every request names.
  """
  @spec protocol_version() :: String.t()
  def protocol_version, do: @protocol_version

  @doc """
  Builds a request for `method` with `params`.

  The request's `_meta` holds the protocol version, empty client capabilities and
  the client info. Keys already in `params["_meta"]` are kept.

  ## Options

    * `:id` - the request id. Defaults to a fresh positive integer.
    * `:client_info` - the `name` and `version` map the server sees. Defaults to
      `pea_mcp` and its version.

  ## Examples

      iex> request =
      ...>   Pea.MCP.Message.request(
      ...>     "tools/call",
      ...>     %{"name" => "get_weather", "arguments" => %{"location" => "Paris"}},
      ...>     id: "call-1",
      ...>     client_info: %{"name" => "my_app", "version" => "1.0.0"}
      ...>   )
      iex> request["params"]["arguments"]
      %{"location" => "Paris"}
      iex> request["params"]["_meta"]["io.modelcontextprotocol/clientInfo"]
      %{"name" => "my_app", "version" => "1.0.0"}

      iex> request = Pea.MCP.Message.request("tools/list", %{"_meta" => %{"traceparent" => "00-ab-cd-01"}})
      iex> request["params"]["_meta"]["traceparent"]
      "00-ab-cd-01"
      iex> is_integer(request["id"])
      true
  """
  @spec request(String.t(), map(), keyword()) :: request()
  def request(method, params \\ %{}, opts \\ [])
      when is_binary(method) and is_map(params) and is_list(opts) do
    meta = %{
      "io.modelcontextprotocol/protocolVersion" => @protocol_version,
      "io.modelcontextprotocol/clientCapabilities" => %{},
      "io.modelcontextprotocol/clientInfo" => Keyword.get(opts, :client_info, @client_info)
    }

    %{
      "jsonrpc" => "2.0",
      "id" => Keyword.get_lazy(opts, :id, fn -> System.unique_integer([:positive]) end),
      "method" => method,
      "params" => Map.update(params, "_meta", meta, &Map.merge(&1, meta))
    }
  end

  @doc """
  Builds a notification for `method` with `params`.

  ## Examples

      iex> Pea.MCP.Message.notification("notifications/cancelled", %{"requestId" => 7})
      %{
        "jsonrpc" => "2.0",
        "method" => "notifications/cancelled",
        "params" => %{"requestId" => 7}
      }
  """
  @spec notification(String.t(), map()) :: %{required(String.t()) => term()}
  def notification(method, params \\ %{}) when is_binary(method) and is_map(params),
    do: %{"jsonrpc" => "2.0", "method" => method, "params" => params}

  @doc """
  Decodes one message from a server.

  Takes a JSON string or a decoded map. Returns `{:error, %Pea.Error{type: :protocol}}`
  for anything that is not a JSON-RPC 2.0 response or notification. A request from
  the server is a protocol error.

  ## Examples

      iex> Pea.MCP.Message.decode(%{
      ...>   "jsonrpc" => "2.0",
      ...>   "id" => 2,
      ...>   "error" => %{"code" => -32602, "message" => "Unknown tool: nope"}
      ...> })
      {:ok, {:error, 2, Pea.MCP.Error.new(-32602, "Unknown tool: nope")}}

      iex> Pea.MCP.Message.decode(
      ...>   ~s({"jsonrpc":"2.0","method":"notifications/progress","params":{"progress":1}})
      ...> )
      {:ok, {:notification, "notifications/progress", %{"progress" => 1}}}

      iex> {:error, error} = Pea.MCP.Message.decode("not json")
      iex> error.type
      :protocol

      iex> {:error, error} = Pea.MCP.Message.decode(%{"jsonrpc" => "2.0", "id" => 3, "method" => "roots/list"})
      iex> error.message
      "the server sent a request"
  """
  @spec decode(binary() | map()) :: {:ok, t()} | {:error, Pea.Error.t()}
  def decode(json) when is_binary(json) do
    case JSON.decode(json) do
      {:ok, message} -> decode(message)
      {:error, reason} -> protocol_error("the message is not JSON", %{reason: reason})
    end
  end

  def decode(%{"jsonrpc" => "2.0", "id" => id, "result" => result})
      when is_id(id) and is_map(result),
      do: {:ok, {:result, id, result}}

  def decode(
        %{"jsonrpc" => "2.0", "error" => %{"code" => code, "message" => text} = error} = message
      )
      when is_integer(code) and is_binary(text) do
    case Map.get(message, "id") do
      id when is_id(id) or is_nil(id) ->
        {:ok, {:error, id, Pea.MCP.Error.new(code, text, error["data"])}}

      _other ->
        protocol_error("the error response's id is not a string or integer", %{message: message})
    end
  end

  def decode(%{"jsonrpc" => "2.0", "method" => method} = message)
      when is_binary(method) and not is_map_key(message, "id") do
    case Map.get(message, "params", %{}) do
      params when is_map(params) -> {:ok, {:notification, method, params}}
      _other -> protocol_error("the notification's params are not an object", %{message: message})
    end
  end

  def decode(%{"jsonrpc" => "2.0", "method" => method, "id" => _id} = message)
      when is_binary(method),
      do: protocol_error("the server sent a request", %{message: message})

  def decode(message), do: protocol_error("the message is not JSON-RPC 2.0", %{message: message})

  @doc """
  Returns the type of a result.

  A result with no `resultType` is `:complete`. Any value other than `"complete"`
  or `"input_required"` returns `{:error, %Pea.Error{type: :protocol}}`.

  ## Examples

      iex> Pea.MCP.Message.result_type(%{"resultType" => "complete", "tools" => []})
      {:ok, :complete}

      iex> Pea.MCP.Message.result_type(%{"resultType" => "input_required", "requestState" => "abc"})
      {:ok, :input_required}

      iex> Pea.MCP.Message.result_type(%{"tools" => []})
      {:ok, :complete}

      iex> {:error, error} = Pea.MCP.Message.result_type(%{"resultType" => "task"})
      iex> error.message
      "unknown resultType \\"task\\""
  """
  @spec result_type(map()) :: {:ok, :complete | :input_required} | {:error, Pea.Error.t()}
  def result_type(result) when is_map(result) do
    case Map.get(result, "resultType", "complete") do
      "complete" -> {:ok, :complete}
      "input_required" -> {:ok, :input_required}
      other -> protocol_error("unknown resultType #{inspect(other)}", %{result: result})
    end
  end

  defp protocol_error(message, detail),
    do: {:error, Pea.Error.new(:protocol, message: message, detail: detail)}
end
