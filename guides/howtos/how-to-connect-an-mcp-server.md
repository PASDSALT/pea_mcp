# How to connect an MCP server

This guide shows how to give a Pea session the tools of an MCP server. The server
speaks MCP `2026-07-28`, remotely over Streamable HTTP or locally over stdio.

## Build a client

`Pea.MCP.Client.new/2` takes the server's MCP endpoint and a name. The name goes
into every tool name. Pass the token as a header:

```elixir
client =
  Pea.MCP.Client.new("https://mcp.linear.app/mcp/readonly",
    name: "linear",
    headers: [{"authorization", "Bearer " <> System.fetch_env!("LINEAR_API_KEY")}]
  )
```

To check the server before a session uses it, call `Pea.MCP.Client.discover/1`:

```elixir
{:ok, server} = Pea.MCP.Client.discover(client)
server["capabilities"]
# %{"tools" => %{"listChanged" => false}}
```

## Give a session the tools

`Pea.MCP.tools/2` lists the server's tools. Add them to the session's tools:

```elixir
{:ok, mcp_tools} = Pea.MCP.tools(client)

{:ok, session} =
  Pea.start_session(
    model: Pea.Model.new(Pea.API.LocalMessages, "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M"),
    tools: [Pea.Tool.Read | mcp_tools]
  )

:ok = Pea.send(session, "Which Linear teams do I belong to?")
```

The model sees each tool as `mcp__linear__<tool name>`. Calls go to the server.

The list is read once, when you call `Pea.MCP.tools/2`. To pick up tools the server
adds later, call it again and start a new session.

## Connect a local server

A local server runs as a child process and speaks MCP over stdio. Start a
`Pea.MCP.Stdio` for it under your supervisor. Pass credentials in `:env`:

```elixir
children = [
  {Pea.MCP.Stdio,
   id: "github",
   name: MyApp.GitHubMCP,
   command: "github-mcp-server",
   args: ["stdio"],
   env: [{"GITHUB_TOKEN", System.fetch_env!("GITHUB_TOKEN")}]}
]

{:ok, supervisor} = Supervisor.start_link(children, strategy: :one_for_one)
```

Build a client for the process with `Pea.MCP.Client.stdio/2`. From there it works
like an HTTP client:

```elixir
client = Pea.MCP.Client.stdio(MyApp.GitHubMCP, name: "github")
{:ok, mcp_tools} = Pea.MCP.tools(client)
```

The server's stderr goes to `<tmp>/pea_mcp/github.stderr.log`. Set `:stderr` to
write it somewhere else. Read that file when a server fails to start:

```elixir
{Pea.MCP.Stdio, id: "github", command: "github-mcp-server", stderr: "log/github-mcp.log"}
```

A request waits 60 s for its reply. Set `:timeout` on the client to change it:

```elixir
Pea.MCP.Client.stdio(MyApp.GitHubMCP, name: "github", timeout: 120_000)
```

## Connect several servers

Give each client its own name. Join the lists:

```elixir
{:ok, linear} = Pea.MCP.tools(linear_client)
{:ok, docs} = Pea.MCP.tools(docs_client)

Pea.start_session(model: model, tools: linear ++ docs)
```

Two clients with the same name produce the same tool names. `Pea.start_session/1`
refuses a list with a name in it twice.

## Call MCP tools from codemode

This example uses the optional [QuickJS runtime](https://github.com/PASDSALT/pea_codemode_quickjs/tree/v0.2.0).
Pass `:codemode` to `Pea.MCP.tools/2`. Each tool gets that option:

```elixir
{:ok, mcp_tools} = Pea.MCP.tools(client, codemode: :on)

Pea.start_session(
  model: model,
  tools: mcp_tools,
  codemode: [runtime: Pea.Codemode.QuickJS]
)
```

A script gets a tool's structured content as an object when the server sends one.

## Set a timeout

`:http_opts` sets how long a request waits for the server:

```elixir
Pea.MCP.Client.new(url, name: "slow", http_opts: [receive_timeout: 60_000])
```

## Find a missing tool

`Pea.MCP.tools/2` leaves out a tool it can't use and logs a warning with the reason:

```text
[warning] leaving out MCP tool "export.v2": JSV cannot build its inputSchema: ...
```

See `Pea.MCP` for the naming rules and `Pea.MCP.Client.list_tools/1` for the
schema checks.
