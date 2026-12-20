defmodule Pea.MCP.Client do
  @schema NimbleOptions.new!(
            name: [
              type: {:custom, __MODULE__, :validate_name, []},
              required: true,
              doc:
                "The server's name. Letters, digits, `_` and `-`. Tool names start with `mcp__<name>__`."
            ],
            headers: [
              type: {:list, {:tuple, [:string, :string]}},
              default: [],
              doc: "Headers sent with every request, such as `authorization`."
            ],
            http_opts: [
              type: :keyword_list,
              default: [],
              doc: "`:receive_timeout` and `:pool_timeout`, passed to `Pea.API.HTTP.stream/4`."
            ],
            client_info: [
              type: {:map, :string, :string},
              doc:
                "The `name` and `version` the server sees. Defaults to `pea_mcp` and its version."
            ]
          )

  @stdio_schema NimbleOptions.new!(
                  name: [
                    type: {:custom, __MODULE__, :validate_name, []},
                    required: true,
                    doc: "The server's name. Letters, digits, `_` and `-`."
                  ],
                  timeout: [
                    type: {:or, [:pos_integer, {:in, [:infinity]}]},
                    default: 60_000,
                    doc: "Milliseconds a request waits for its reply."
                  ],
                  client_info: [
                    type: {:map, :string, :string},
                    doc: "The `name` and `version` the server sees."
                  ]
                )

  @moduledoc """
  Holds the address and settings for one MCP server.

  A client is a plain struct. Build one per server and share it between sessions.

      client =
        Pea.MCP.Client.new("https://mcp.example.com/mcp",
          name: "example",
          headers: [{"authorization", "Bearer " <> token}]
        )

      {:ok, _server} = Pea.MCP.Client.discover(client)
      {:ok, [tool | _rest]} = Pea.MCP.Client.list_tools(client)
      {:ok, result} = Pea.MCP.Client.call_tool(client, tool, %{"limit" => 2})
      # result: %{"resultType" => "complete", "content" => [%{"type" => "text", ...}]}

  ## Errors

  Every call returns `{:error, %Pea.MCP.Error{}}` for an error the server sent.
  It returns `{:error, %Pea.Error{}}` for a failure on the way. See `Pea.MCP.HTTP`.

  ## Options

  #{NimbleOptions.docs(@schema)}

  ## Stdio

  `stdio/2` builds a client for a `Pea.MCP.Stdio` process.

      client = Pea.MCP.Client.stdio(MyApp.GitHubMCP, name: "github")

  #{NimbleOptions.docs(@stdio_schema)}
  """

  alias Pea.MCP.{Headers, HTTP, Message, Stdio}

  require Logger

  @retries 3

  @enforce_keys [:transport, :name]
  defstruct [:transport, :name, :client_info, headers: [], http_opts: [], timeout: 60_000]

  @typedoc """
  How requests reach the server

      {:http, url}       # Streamable HTTP to the MCP endpoint at url
      {:stdio, server}   # a Pea.MCP.Stdio process
  """
  @type transport :: {:http, String.t()} | {:stdio, GenServer.server()}

  @typedoc "What a call returns on failure."
  @type error :: Pea.MCP.Error.t() | Pea.Error.t()

  @typedoc """
  A client

    * `transport` - See `t:transport/0`.
    * `name` - the server's name, as you set it.
    * `headers` - sent with every HTTP request.
    * `http_opts` - passed to `Pea.API.HTTP.stream/4`.
    * `timeout` - how long a stdio request waits for its reply.
    * `client_info` - the `name` and `version` map the server sees. `nil` sends
      `pea_mcp` and its version.
  """
  @type t :: %__MODULE__{
          transport: transport(),
          name: String.t(),
          headers: [{String.t(), String.t()}],
          http_opts: keyword(),
          timeout: timeout(),
          client_info: %{String.t() => String.t()} | nil
        }

  @doc """
  Builds a client for the MCP endpoint at `url`.

  Raises `ArgumentError` for a URL that is not `http` or `https`. Raises
  `NimbleOptions.ValidationError` for invalid options.

  ## Examples

      iex> client =
      ...>   Pea.MCP.Client.new("https://mcp.example.com/mcp",
      ...>     name: "example",
      ...>     http_opts: [receive_timeout: 60_000]
      ...>   )
      iex> {client.transport, client.name, client.http_opts}
      {{:http, "https://mcp.example.com/mcp"}, "example", [receive_timeout: 60_000]}

      iex> Pea.MCP.Client.new("mcp.example.com", name: "example")
      ** (ArgumentError) an MCP endpoint is an http or https URL, got: "mcp.example.com"
  """
  @spec new(String.t(), keyword()) :: t()
  def new(url, opts \\ []) when is_binary(url) and is_list(opts) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host}
      when scheme in ["http", "https"] and host not in [nil, ""] ->
        opts = NimbleOptions.validate!(opts, @schema)
        struct!(__MODULE__, [transport: {:http, url}] ++ opts)

      _other ->
        raise ArgumentError, "an MCP endpoint is an http or https URL, got: #{inspect(url)}"
    end
  end

  @doc """
  Builds a client for the `Pea.MCP.Stdio` process `server`.

  Raises `NimbleOptions.ValidationError` for invalid options.

  ## Examples

      iex> client = Pea.MCP.Client.stdio(MyApp.GitHubMCP, name: "github")
      iex> {client.transport, client.name, client.timeout}
      {{:stdio, MyApp.GitHubMCP}, "github", 60000}
  """
  @spec stdio(GenServer.server(), keyword()) :: t()
  def stdio(server, opts) when is_list(opts) do
    opts = NimbleOptions.validate!(opts, @stdio_schema)
    struct!(__MODULE__, [transport: {:stdio, server}] ++ opts)
  end

  @doc false
  @spec validate_name(term()) :: {:ok, String.t()} | {:error, String.t()}
  def validate_name(name) when is_binary(name) do
    if name =~ ~r/\A[a-zA-Z0-9_-]+\z/,
      do: {:ok, name},
      else: {:error, "a server name is letters, digits, _ and -, got: #{inspect(name)}"}
  end

  def validate_name(name), do: {:error, "a server name is a string, got: #{inspect(name)}"}

  @doc """
  Sends `method` with `params` and returns the result.

  The request carries the client's `client_info`. Over HTTP, `opts` go to
  `Pea.MCP.HTTP.request/3`. Over stdio, the request waits up to the client's
  `timeout`.
  """
  @spec request(t(), String.t(), map(), keyword()) :: {:ok, map()} | {:error, error()}
  def request(%__MODULE__{} = client, method, params \\ %{}, opts \\ []) do
    info = if client.client_info, do: [client_info: client.client_info], else: []
    request = Message.request(method, params, info)

    case client.transport do
      {:http, _url} -> HTTP.request(client, request, opts)
      {:stdio, server} -> Stdio.request(server, request, client.timeout)
    end
  end

  @doc """
  Sends `server/discover` and returns the server's discover result.

  The result holds `supportedVersions`, `capabilities`, and, when the server sends
  them, `instructions` and `_meta["io.modelcontextprotocol/serverInfo"]`. Returns
  `{:error, %Pea.Error{type: :protocol}}` when `supportedVersions` does not include
  `Pea.MCP.Message.protocol_version/0`.
  """
  @spec discover(t()) :: {:ok, map()} | {:error, error()}
  def discover(%__MODULE__{} = client) do
    with {:ok, result} <- complete(request(client, "server/discover")) do
      versions = Map.get(result, "supportedVersions")

      if is_list(versions) and Message.protocol_version() in versions do
        {:ok, result}
      else
        protocol_error(
          "the server supports #{inspect(versions)}, not #{inspect(Message.protocol_version())}",
          %{result: result}
        )
      end
    end
  end

  @doc """
  Returns the server's tools, every page of them.

  Each tool is the map the server sent. A tool is left out, with a logged warning,
  when its `inputSchema` has an invalid `x-mcp-header`, or when JSV cannot build its
  `inputSchema` or `outputSchema`.
  """
  @spec list_tools(t()) :: {:ok, [map()]} | {:error, error()}
  def list_tools(%__MODULE__{} = client), do: list_tools(client, nil, [], [])

  defp list_tools(client, cursor, acc, seen) do
    params = if cursor, do: %{"cursor" => cursor}, else: %{}

    with {:ok, result} <- complete(request(client, "tools/list", params)),
         {:ok, tools} <- tools(result) do
      acc = acc ++ Enum.filter(tools, &usable?(&1, client.transport))

      case Map.get(result, "nextCursor") do
        nil -> {:ok, acc}
        next when is_binary(next) -> next_page(client, next, acc, seen)
        other -> protocol_error("nextCursor is not a string", %{next_cursor: other})
      end
    end
  end

  defp next_page(client, cursor, acc, seen) do
    if cursor in seen do
      protocol_error("the server sent cursor #{inspect(cursor)} twice", %{cursor: cursor})
    else
      list_tools(client, cursor, acc, [cursor | seen])
    end
  end

  defp tools(%{"tools" => tools}) when is_list(tools), do: {:ok, tools}

  defp tools(result),
    do: protocol_error("the tools/list result has no tools list", %{result: result})

  defp usable?(tool, transport) do
    case check(tool, transport) do
      :ok ->
        true

      {:error, reason} ->
        Logger.warning("leaving out MCP tool #{inspect(tool["name"])}: #{reason}")
        false
    end
  end

  defp check(%{"name" => name, "inputSchema" => input} = tool, transport)
       when is_binary(name) and is_map(input) do
    with :ok <- headers_valid(input, transport),
         :ok <- buildable("inputSchema", input) do
      case Map.get(tool, "outputSchema") do
        nil -> :ok
        output when is_map(output) -> buildable("outputSchema", output)
        _other -> {:error, "outputSchema is not an object"}
      end
    end
  end

  defp check(_tool, _transport),
    do: {:error, "a tool needs a string name and an object inputSchema"}

  # `x-mcp-header` names an HTTP header. Stdio ignores it.
  defp headers_valid(input, {:http, _url}) do
    with {:ok, _params} <- Headers.params(input), do: :ok
  end

  defp headers_valid(_input, {:stdio, _server}), do: :ok

  defp buildable(field, schema) do
    case JSV.build(schema) do
      {:ok, _root} -> :ok
      {:error, error} -> {:error, "JSV cannot build its #{field}: #{Exception.message(error)}"}
    end
  end

  @doc """
  Calls `tool` with `arguments` and returns the complete result.

  `tool` is a map from `list_tools/1`. Over HTTP, the request carries the
  `Mcp-Param-*` headers its `inputSchema` marks.

  A server can reply `input_required` with only a `requestState`. The call is then
  sent again with that state, up to #{@retries} times. A reply with `inputRequests`
  returns `{:error, %Pea.Error{type: :protocol}}`.

  ## Examples

      {:ok, result} = Pea.MCP.Client.call_tool(client, tool, %{"location" => "Paris"})
      # result: %{"resultType" => "complete", "content" => [...], "isError" => false}
  """
  @spec call_tool(t(), map(), map()) :: {:ok, map()} | {:error, error()}
  def call_tool(%__MODULE__{} = client, %{"name" => name} = tool, arguments)
      when is_map(arguments) do
    case param_headers(client.transport, tool, arguments) do
      {:ok, headers} ->
        call(client, %{"name" => name, "arguments" => arguments}, headers, @retries)

      {:error, reason} ->
        protocol_error("tool #{inspect(name)} has an invalid x-mcp-header: #{reason}", %{
          tool: tool
        })
    end
  end

  defp param_headers({:http, _url}, tool, arguments) do
    with {:ok, params} <- Headers.params(Map.get(tool, "inputSchema", %{})),
         do: {:ok, Headers.param_headers(params, arguments)}
  end

  defp param_headers({:stdio, _server}, _tool, _arguments), do: {:ok, []}

  defp call(client, params, headers, retries) do
    with {:ok, result} <- request(client, "tools/call", params, headers: headers),
         {:ok, type} <- Message.result_type(result) do
      case {type, result} do
        {:complete, result} ->
          {:ok, result}

        {:input_required, %{"inputRequests" => requests}} when map_size(requests) > 0 ->
          protocol_error("the server asked for input pea_mcp does not provide", %{result: result})

        {:input_required, _result} when retries == 0 ->
          protocol_error("the server asked for input #{@retries + 1} times", %{result: result})

        {:input_required, result} ->
          call(client, retry_params(params, result), headers, retries - 1)
      end
    end
  end

  defp retry_params(params, %{"requestState" => state}) when is_binary(state),
    do: Map.put(params, "requestState", state)

  defp retry_params(params, _result), do: Map.delete(params, "requestState")

  # Results of requests that cannot take more input.
  defp complete({:ok, result}) do
    case Message.result_type(result) do
      {:ok, :complete} ->
        {:ok, result}

      {:ok, :input_required} ->
        protocol_error("the server asked for input on a request that takes none", %{
          result: result
        })

      {:error, error} ->
        {:error, error}
    end
  end

  defp complete({:error, error}), do: {:error, error}

  defp protocol_error(message, detail),
    do: {:error, Pea.Error.new(:protocol, message: message, detail: detail)}
end
