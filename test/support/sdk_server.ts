// An MCP server built on the official TypeScript SDK, served over stdio. The
// :external stdio test runs it with `deno run`.
import { McpServer } from "npm:@modelcontextprotocol/server@2.3.0";
import { serveStdio } from "npm:@modelcontextprotocol/server@2.3.0/stdio";
import * as z from "npm:zod@^4/v4";

function buildServer(): McpServer {
  const server = new McpServer({ name: "pea-mcp-sdk-check", version: "1.0.0" });

  server.registerTool(
    "calc.add",
    {
      title: "Add",
      description: "Add two numbers",
      inputSchema: z.object({ a: z.number(), b: z.number() }),
      outputSchema: z.object({ sum: z.number() }),
    },
    async ({ a, b }) => ({
      content: [{ type: "text", text: `${a} + ${b} = ${a + b}` }],
      structuredContent: { sum: a + b },
    }),
  );

  return server;
}

void serveStdio(buildServer);
