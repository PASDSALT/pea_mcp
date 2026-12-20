# Local MCP calculator for offline.exs. Stdout carries only JSON-RPC replies.
tool = %{
  name: "calc.add",
  description: "Add two integers",
  inputSchema: %{
    type: "object",
    properties: %{a: %{type: "integer"}, b: %{type: "integer"}},
    required: ["a", "b"]
  }
}

for line <- IO.stream(:stdio, :line), %{"id" => id} = request <- [JSON.decode!(line)] do
  result =
    case request do
      %{"method" => "server/discover"} ->
        %{supportedVersions: ["2026-07-28"], capabilities: %{tools: %{}}}

      %{"method" => "tools/list"} ->
        %{tools: [tool]}

      %{"method" => "tools/call", "params" => %{"name" => "calc.add", "arguments" => args}} ->
        sum = args["a"] + args["b"]
        %{content: [%{type: "text", text: to_string(sum)}], structuredContent: %{sum: sum}}
    end

  IO.puts(
    JSON.encode!(%{jsonrpc: "2.0", id: id, result: Map.put(result, :resultType, "complete")})
  )
end
