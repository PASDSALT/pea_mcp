defmodule Pea.MCP.Error do
  @moduledoc """
  Holds a JSON-RPC error that an MCP server sent.

  `Pea.MCP.Message.decode/1` builds one from an error response. `type` names the
  codes the JSON-RPC and MCP specs define.

      {:ok, {:error, 1, error}} =
        Pea.MCP.Message.decode(
          ~s({"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"Method not found"}})
        )

      error.type
      #=> :method_not_found

  Transport failures and messages that don't decode are a `Pea.Error`.
  """

  @enforce_keys [:type, :code, :message]
  defstruct [:type, :code, :message, :data]

  @typedoc """
  The name of a defined error code

    * `:parse_error` - `-32700`
    * `:invalid_request` - `-32600`
    * `:method_not_found` - `-32601`
    * `:invalid_params` - `-32602`
    * `:internal_error` - `-32603`
    * `:header_mismatch` - `-32020`
    * `:missing_required_client_capability` - `-32021`
    * `:unsupported_protocol_version` - `-32022`
    * `:other` - any other code
  """
  @type type ::
          :parse_error
          | :invalid_request
          | :method_not_found
          | :invalid_params
          | :internal_error
          | :header_mismatch
          | :missing_required_client_capability
          | :unsupported_protocol_version
          | :other

  @typedoc """
  An error

    * `type` - See `t:type/0`.
    * `code` - the JSON-RPC error code, as sent.
    * `message` - the server's description of the error.
    * `data` - any extra detail, as sent. `nil` when absent.
  """
  @type t :: %__MODULE__{
          type: type(),
          code: integer(),
          message: String.t(),
          data: term()
        }

  @types %{
    -32_700 => :parse_error,
    -32_600 => :invalid_request,
    -32_601 => :method_not_found,
    -32_602 => :invalid_params,
    -32_603 => :internal_error,
    -32_020 => :header_mismatch,
    -32_021 => :missing_required_client_capability,
    -32_022 => :unsupported_protocol_version
  }

  @doc """
  Builds an error from its code, message and data.

  ## Examples

      iex> Pea.MCP.Error.new(-32022, "Unsupported protocol version", %{"supported" => ["2025-11-25"]})
      %Pea.MCP.Error{
        type: :unsupported_protocol_version,
        code: -32022,
        message: "Unsupported protocol version",
        data: %{"supported" => ["2025-11-25"]}
      }

      iex> Pea.MCP.Error.new(-31000, "Quota exceeded").type
      :other
  """
  @spec new(integer(), String.t(), term()) :: t()
  def new(code, message, data \\ nil) when is_integer(code) and is_binary(message) do
    %__MODULE__{type: Map.get(@types, code, :other), code: code, message: message, data: data}
  end
end
