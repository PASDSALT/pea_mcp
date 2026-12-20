alias Pea.MCP.{Client, Stdio}

script = Path.join(__DIR__, "calculator.exs")
children = [{Stdio, id: "demo", name: Demo.Calculator, command: "elixir", args: [script]}]
{:ok, supervisor} = Supervisor.start_link(children, strategy: :one_for_one)

try do
  client = Client.stdio(Demo.Calculator, name: "demo")
  {:ok, [{Pea.MCP.Tool, opts} = tool]} = Pea.MCP.tools(client)
  "mcp__demo__calc_add" = Pea.Tool.name(tool)
  context = Pea.Tool.Context.new(tool_call_id: "demo", opts: opts)
  {:ok, %{"sum" => 42}} = Pea.Tool.call(Pea.MCP.Tool, %{"a" => 20, "b" => 22}, context)
  IO.puts("mcp__demo__calc_add returned 42")
after
  Supervisor.stop(supervisor)
end
