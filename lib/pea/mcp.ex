defmodule Pea.MCP do
  @moduledoc """
  Gives Pea sessions the tools of MCP servers.

  `tools/2` lists a server's tools and returns them as Pea tools. Pass them to
  `Pea.start_session/1` next to any others.

      client =
        Pea.MCP.Client.new("https://mcp.linear.app/mcp/readonly",
          name: "linear",
          headers: [{"authorization", "Bearer " <> token}]
        )

      {:ok, mcp_tools} = Pea.MCP.tools(client)

      Pea.start_session(model: model, tools: [Pea.Tool.Read | mcp_tools])

  ## Tool names

  Each tool is named `mcp__<server name>__<tool name>`. Dots in the tool name become
  underscores.

      # "list_teams" on a client named "linear"
      "mcp__linear__list_teams"

  A name longer than 64 characters, or with characters other than letters, digits,
  `_` and `-`, leaves its tool out with a logged warning. So does a name already
  taken by another tool of the same server.
  """

  alias Pea.API.ToolDecl
  alias Pea.MCP.Client

  require Logger

  @name ~r/\A[a-zA-Z0-9_-]{1,64}\z/

  @doc """
  Returns the server's tools as Pea tools.

  Each tool is `{Pea.MCP.Tool, opts}`. Its declaration has the tool's description,
  or its title when there is none. The output schema is kept when it describes an
  object.

  ## Options

    * `:codemode` - passed to each tool. See `Pea.Tool.build_list/2`. Omitted by
      default.
  """
  @spec tools(Client.t(), keyword()) :: {:ok, [Pea.Tool.t()]} | {:error, Client.error()}
  def tools(%Client{} = client, opts \\ []) when is_list(opts) do
    extra = Keyword.take(opts, [:codemode])

    with {:ok, tools} <- Client.list_tools(client) do
      {:ok,
       tools
       |> Enum.flat_map(&wrap(client, &1, extra))
       |> unique()}
    end
  end

  defp wrap(client, tool, extra) do
    name = "mcp__#{client.name}__" <> String.replace(tool["name"], ".", "_")

    if name =~ @name do
      decl =
        ToolDecl.new(name, description(tool), tool["inputSchema"],
          output_schema: output_schema(tool)
        )

      [{Pea.MCP.Tool, [client: client, tool: tool, decl: decl] ++ extra}]
    else
      Logger.warning(
        "leaving out MCP tool #{inspect(tool["name"])}: #{inspect(name)} is not a valid tool name"
      )

      []
    end
  end

  defp description(%{"description" => description}) when is_binary(description), do: description
  defp description(%{"title" => title}) when is_binary(title), do: title
  defp description(_tool), do: ""

  defp output_schema(%{"outputSchema" => %{"type" => "object"} = schema}), do: schema
  defp output_schema(_tool), do: nil

  defp unique(tools) do
    {kept, _names} =
      Enum.flat_map_reduce(tools, %{}, fn {_module, opts} = tool, names ->
        name = opts[:decl].name

        if Map.has_key?(names, name) do
          Logger.warning(
            "leaving out MCP tool #{inspect(opts[:tool]["name"])}: #{inspect(name)} is taken"
          )

          {[], names}
        else
          {[tool], Map.put(names, name, true)}
        end
      end)

    kept
  end
end
