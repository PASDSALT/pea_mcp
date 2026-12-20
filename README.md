# Pea.MCP

**Pea.MCP** is a [Model Context Protocol (MCP)](https://modelcontextprotocol.io) client for [Pea](https://github.com/PASDSALT/pea) (Pat's Elixir Agent). It connects Pea sessions to external MCP tool servers—either remotely over Streamable HTTP or locally as supervised stdio child processes—discovers their tools, validates their JSON Schemas, and wraps each one as a standard `Pea.Tool` ready for `Pea.start_session/1` or `Pea.Tool.Codemode`.

> **Note:** `Pea.MCP` speaks MCP protocol version `2026-07-28` (`server/discover`, `tools/list`, `tools/call`). It is a client for MCP tools—not an MCP server framework—and does not negotiate older protocol versions. Tool discovery happens once when you call `Pea.MCP.tools/2` (call it again and start a new session to pick up tools added later). Deno is not required at runtime; it is only needed if you run the optional SDK integration test file.

## Why this exists

Writing custom `Pea.Tool` modules works well for capabilities native to your Elixir app, but teams frequently want an agent to talk to existing services, issue trackers, docs servers, or local CLIs that already expose an MCP interface:

- **One client instead of one-off adapters.** Connect any MCP `2026-07-28` server over Streamable HTTP or stdio and mix its tools right alongside built-in Pea tools like `Pea.Tool.Read`.
- **Safe namespacing and schema validation.** Multiple MCP servers can share one session without name collisions (`mcp__<server>__<tool>`), and tools with invalid names or unusable JSON Schemas are skipped with a warning instead of failing session startup.
- **Keeping MCP out of Pea's core.** Streamable HTTP transport, JSON-RPC framing, supervised stdio child processes, and MCP content-block translation stay in a dedicated companion package rather than bloating `pea` core.

## How it works

- **Two transports, one client (`Pea.MCP.Client`, `Pea.MCP.HTTP`, `Pea.MCP.Stdio`).** `Pea.MCP.Client.new/2` connects to a remote Streamable HTTP endpoint (with custom headers and `:http_opts` timeouts). For local servers, supervise `Pea.MCP.Stdio` under your application tree (stderr is logged to `<tmp>/pea_mcp/<id>.stderr.log` or a configured `:stderr` file) and build a client with `Pea.MCP.Client.stdio/2`. Clients are plain structs you can share across sessions.
- **Tool discovery and translation (`Pea.MCP`, `Pea.MCP.Tool`).** `Pea.MCP.tools/2` fetches the server's tool list, validates each `inputSchema` (and object `outputSchema` when provided), and returns `{Pea.MCP.Tool, opts}` entries named `mcp__<server>__<tool>` (dots become underscores). Tools run in `:parallel` mode, translate MCP text, image, audio, and resource blocks into `Pea.Content` blocks, and surface `isError: true` as Pea tool errors.
- **Codemode support.** Pass `codemode: :on` or `codemode: :only` to `Pea.MCP.tools/2` so codemode scripts can invoke MCP tools directly—receiving `structuredContent` as a native JavaScript object whenever the server returns one.
- **JSON-RPC helpers and errors (`Pea.MCP.Message`, `Pea.MCP.Error`).** Lower-level helpers encode JSON-RPC 2.0 requests and decode server messages. Server-returned JSON-RPC errors surface as `{:error, %Pea.MCP.Error{}}`, while transport or HTTP failures surface as `{:error, %Pea.Error{}}`.

## Try it

Requires Elixir 1.20 or later and Erlang/OTP 29 (verified on Elixir 1.20.4 and OTP 29).

### Install

Add `:pea` and `:pea_mcp` to your `mix.exs` dependencies:

```elixir
def deps do
  [
    {:pea, github: "PASDSALT/pea", tag: "v0.1.0"},
    {:pea_mcp, github: "PASDSALT/pea_mcp", tag: "v0.1.0"}
  ]
end
```

### Run the standalone offline example (no model, API key, or Deno needed)

From a checkout of this repository, run [examples/offline.exs](https://github.com/PASDSALT/pea_mcp/blob/v0.1.0/examples/offline.exs) (which launches the paired [examples/calculator.exs](https://github.com/PASDSALT/pea_mcp/blob/v0.1.0/examples/calculator.exs) server). It starts a local Elixir calculator over stdio, discovers `calc.add`, calls it as `mcp__demo__calc_add` through `Pea.Tool.call/3`, verifies the structured sum `42`, and stops the server. Only `elixir` on `PATH` is required:

```sh
mix deps.get --check-locked
mix run examples/offline.exs
```

Expected output:

```text
mcp__demo__calc_add returned 42
```

### Connect a local stdio server

Supervise `Pea.MCP.Stdio` before listing or calling tools. Run from the checkout root to talk directly to the bundled calculator:

```elixir
children = [
  {Pea.MCP.Stdio,
   id: "demo",
   name: Demo.Calculator,
   command: "elixir",
   args: [Path.expand("examples/calculator.exs")]}
]

{:ok, supervisor} = Supervisor.start_link(children, strategy: :one_for_one)

try do
  client = Pea.MCP.Client.stdio(Demo.Calculator, name: "demo")
  {:ok, [tool]} = Pea.MCP.Client.list_tools(client)
  {:ok, result} = Pea.MCP.Client.call_tool(client, tool, %{"a" => 20, "b" => 22})
  %{"sum" => 42} = result["structuredContent"]
after
  Supervisor.stop(supervisor)
end
```

### Connect a remote Streamable HTTP server

Unlike the offline examples above, this snippet queries Linear's read-only MCP endpoint using `LINEAR_API_KEY`. It loads the server's tools, starts a Pea session with them, and stops immediately without sending a prompt:

```elixir
client =
  Pea.MCP.Client.new("https://mcp.linear.app/mcp/readonly",
    name: "linear",
    headers: [{"authorization", "Bearer " <> System.fetch_env!("LINEAR_API_KEY")}]
  )

{:ok, mcp_tools} = Pea.MCP.tools(client)
model = Pea.Model.new(Pea.API.LlamaCpp, "qwen3-8b")
{:ok, session} = Pea.start_session(model: model, tools: [Pea.Tool.Read | mcp_tools])
:ok = Pea.stop_session(session)
```

See [How to connect an MCP server](guides/howtos/how-to-connect-an-mcp-server.md) for a walkthrough covering HTTP, stdio, multiple servers, timeouts, missing-tool diagnostics, and codemode.

### Build and decode JSON-RPC messages locally

```elixir
request = Pea.MCP.Message.request("tools/list", %{}, id: 1)
body = JSON.encode!(request)
%{"method" => "tools/list"} = JSON.decode!(body)

response_body = ~s({"jsonrpc":"2.0","id":1,"result":{"resultType":"complete","tools":[]}})
{:ok, {:result, 1, %{"tools" => []}}} = Pea.MCP.Message.decode(response_body)
```

### Run the test suite

From a checkout of this repository, run the offline suite or full quality gate:

```sh
mix test
mix check
```

- `mix test` runs 147 offline checks (114 tests and 33 doctests) against local HTTP and stdio fixtures, excluding the 9 external tests—no network access, API keys, or Deno are needed.
- `mix check` runs formatting (`format --check-formatted`), strict compilation (`compile --warnings-as-errors`), `credo --strict`, ExDoc (`docs --warnings-as-errors`), `mix test`, and Dialyzer.

Two optional external suites can be run independently:

```sh
# 6 SDK interoperability tests — requires Deno on PATH (downloads npm packages on first run)
mix test --include external test/pea/mcp/sdk_test.exs

# 3 live Linear tests — requires LINEAR_API_KEY and queries a real Linear workspace
mix test --include external test/pea/mcp/linear_test.exs
```

## Guides

- [How to connect an MCP server](guides/howtos/how-to-connect-an-mcp-server.md)

## License and dependencies

The [MIT License](https://github.com/PASDSALT/pea_mcp/blob/v0.1.0/LICENSE) covers Pea.MCP's original code, tests, examples, and documentation in this repository.

Mix fetches dependencies separately, each under its own license:

- **Runtime:** [pea](https://github.com/PASDSALT/pea) (MIT, pinned at `v0.1.0`), [nimble_options](https://hex.pm/packages/nimble_options) (Apache 2.0), and [jsv](https://hex.pm/packages/jsv) (Apache 2.0), along with Pea's Hex dependencies.
- **Development and test:** [credo](https://hex.pm/packages/credo) (MIT), [dialyxir](https://hex.pm/packages/dialyxir) (Apache 2.0), and [ex_doc](https://hex.pm/packages/ex_doc) (Apache 2.0).
