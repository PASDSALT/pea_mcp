defmodule Pea.MCP.Headers do
  @moduledoc """
  Encodes header values and builds `Mcp-Param-*` headers from tool arguments.

  A tool's `inputSchema` marks a property with `x-mcp-header` to mirror its value
  into an HTTP header. `params/1` finds the marked properties. `param_headers/2`
  reads their values from the call arguments.

      iex> schema = %{
      ...>   "type" => "object",
      ...>   "properties" => %{
      ...>     "region" => %{"type" => "string", "x-mcp-header" => "Region"},
      ...>     "query" => %{"type" => "string"}
      ...>   }
      ...> }
      iex> {:ok, params} = Pea.MCP.Headers.params(schema)
      iex> Pea.MCP.Headers.param_headers(params, %{"region" => "us-west1", "query" => "SELECT 1"})
      [{"mcp-param-region", "us-west1"}]
  """

  @typedoc "The property path to a marked parameter, and its header name."
  @type param :: {[String.t()], String.t()}

  @sentinel_prefix "=?base64?"
  @sentinel_suffix "?="
  @primitive_types ["string", "integer", "boolean"]
  # Keywords whose values are data. A key named `x-mcp-header` inside them is not
  # an annotation.
  @data_keywords ["const", "default", "enum", "examples"]

  @doc """
  Encodes one header value.

  Strings of printable ASCII with no leading or trailing space are sent as they are.
  Integers become decimal strings. Booleans become `"true"` or `"false"`. Any other
  string is Base64 encoded as `=?base64?...?=`. So is a string that already has that
  shape.

  ## Examples

      iex> Pea.MCP.Headers.value("us-west1")
      "us-west1"

      iex> Pea.MCP.Headers.value(42)
      "42"

      iex> Pea.MCP.Headers.value(false)
      "false"

      iex> Pea.MCP.Headers.value("Hello, 世界")
      "=?base64?SGVsbG8sIOS4lueVjA==?="

      iex> Pea.MCP.Headers.value(" padded ")
      "=?base64?IHBhZGRlZCA=?="

      iex> Pea.MCP.Headers.value("line1\\nline2")
      "=?base64?bGluZTEKbGluZTI=?="

      iex> Pea.MCP.Headers.value("=?base64?literal?=")
      "=?base64?PT9iYXNlNjQ/bGl0ZXJhbD89?="
  """
  @spec value(String.t() | integer() | boolean()) :: String.t()
  def value(value) when is_boolean(value), do: Atom.to_string(value)
  def value(value) when is_integer(value), do: Integer.to_string(value)

  def value(value) when is_binary(value) do
    if plain?(value) do
      value
    else
      @sentinel_prefix <> Base.encode64(value) <> @sentinel_suffix
    end
  end

  defp plain?(value) do
    printable_ascii?(value) and String.trim(value) == value and not sentinel?(value)
  end

  defp printable_ascii?(<<>>), do: true

  defp printable_ascii?(<<byte, rest::binary>>) when byte in 0x20..0x7E,
    do: printable_ascii?(rest)

  defp printable_ascii?(_value), do: false

  defp sentinel?(value) do
    String.starts_with?(value, @sentinel_prefix) and String.ends_with?(value, @sentinel_suffix)
  end

  @doc """
  Returns the parameters an input schema marks with `x-mcp-header`.

  A marked property is reached from the root through `properties` keys only. Its
  `type` is `"string"`, `"integer"` or `"boolean"`. Its header name is an HTTP
  token, unique within the schema when compared case-insensitively.

  Returns `{:error, reason}` when any annotation breaks these rules.

  ## Examples

      iex> Pea.MCP.Headers.params(%{
      ...>   "type" => "object",
      ...>   "properties" => %{
      ...>     "target" => %{
      ...>       "type" => "object",
      ...>       "properties" => %{"tenant" => %{"type" => "integer", "x-mcp-header" => "Tenant"}}
      ...>     }
      ...>   }
      ...> })
      {:ok, [{["target", "tenant"], "Tenant"}]}

      iex> Pea.MCP.Headers.params(%{"type" => "object"})
      {:ok, []}

      iex> Pea.MCP.Headers.params(%{
      ...>   "type" => "object",
      ...>   "properties" => %{"limit" => %{"type" => "number", "x-mcp-header" => "Limit"}}
      ...> })
      {:error, "x-mcp-header \\"Limit\\" is on limit, of type \\"number\\""}

      iex> Pea.MCP.Headers.params(%{
      ...>   "type" => "object",
      ...>   "properties" => %{
      ...>     "ids" => %{"type" => "array", "items" => %{"type" => "string", "x-mcp-header" => "Id"}}
      ...>   }
      ...> })
      {:error, "an x-mcp-header is reached through something other than properties"}
  """
  @spec params(map()) :: {:ok, [param()]} | {:error, String.t()}
  def params(schema) when is_map(schema) do
    params = reachable(schema, [])

    with :ok <- all_reachable(schema, params),
         :ok <- each_valid(params),
         :ok <- unique(params) do
      {:ok, Enum.map(params, fn {path, name, _schema} -> {path, name} end)}
    end
  end

  defp reachable(%{"properties" => properties}, path) when is_map(properties) do
    properties
    |> Enum.sort()
    |> Enum.flat_map(fn
      {key, %{"x-mcp-header" => name} = schema} ->
        [{path ++ [key], name, schema} | reachable(schema, path ++ [key])]

      {key, schema} when is_map(schema) ->
        reachable(schema, path ++ [key])

      {_key, _schema} ->
        []
    end)
  end

  defp reachable(_schema, _path), do: []

  defp all_reachable(schema, params) do
    if annotations(schema) == length(params) do
      :ok
    else
      {:error, "an x-mcp-header is reached through something other than properties"}
    end
  end

  # Counts every annotation in the schema, reachable or not.
  defp annotations(schema) when is_map(schema) do
    Enum.reduce(schema, 0, fn
      {"x-mcp-header", _name}, count ->
        count + 1

      {keyword, _value}, count when keyword in @data_keywords ->
        count

      {"properties", properties}, count when is_map(properties) ->
        count + annotations(Map.values(properties))

      {_keyword, value}, count ->
        count + annotations(value)
    end)
  end

  defp annotations(list) when is_list(list), do: list |> Enum.map(&annotations/1) |> Enum.sum()
  defp annotations(_value), do: 0

  defp each_valid(params) do
    Enum.find_value(params, :ok, fn {path, name, schema} ->
      case valid(name, schema["type"]) do
        :ok ->
          nil

        {:error, reason} ->
          {:error, "x-mcp-header #{inspect(name)} is on #{Enum.join(path, ".")}, #{reason}"}
      end
    end)
  end

  defp valid(name, type) do
    cond do
      not token?(name) -> {:error, "which is not an HTTP token"}
      not primitive?(type) -> {:error, "of type #{inspect(type)}"}
      true -> :ok
    end
  end

  defp token?(name) when is_binary(name), do: name =~ ~r/\A[!#$%&'*+\-.^_`|~0-9A-Za-z]+\z/
  defp token?(_name), do: false

  defp primitive?(type) when type in @primitive_types, do: true

  defp primitive?(types) when is_list(types) do
    case types -- ["null"] do
      [_ | _] = rest -> Enum.all?(rest, &(&1 in @primitive_types))
      [] -> false
    end
  end

  defp primitive?(_type), do: false

  defp unique(params) do
    names = Enum.map(params, fn {_path, name, _schema} -> String.downcase(name) end)

    case names -- Enum.uniq(names) do
      [] -> :ok
      [name | _rest] -> {:error, "x-mcp-header #{inspect(name)} is used twice"}
    end
  end

  @doc """
  Builds the `Mcp-Param-*` headers for one call.

  Reads each parameter's value at its path in `arguments`. A missing or `nil`
  value sends no header.

  ## Examples

      iex> params = [{["region"], "Region"}, {["target", "tenant"], "Tenant"}]
      iex> Pea.MCP.Headers.param_headers(params, %{"target" => %{"tenant" => 7}})
      [{"mcp-param-tenant", "7"}]

      iex> Pea.MCP.Headers.param_headers([{["region"], "Region"}], %{"region" => nil})
      []
  """
  @spec param_headers([param()], map()) :: [{String.t(), String.t()}]
  def param_headers(params, arguments) when is_list(params) and is_map(arguments) do
    for {path, name} <- params,
        value <- [fetch(arguments, path)],
        is_binary(value) or is_integer(value) or is_boolean(value),
        do: {"mcp-param-" <> String.downcase(name), value(value)}
  end

  defp fetch(value, []), do: value
  defp fetch(%{} = map, [key | rest]), do: map |> Map.get(key) |> fetch(rest)
  defp fetch(_value, _path), do: nil
end
