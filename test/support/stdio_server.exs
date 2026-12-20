# A scripted MCP server for the Pea.MCP.Stdio tests. Run with `elixir`.
#
#   MCP_TEST_SCRIPT  JSON object from "method:name" or "method" to a reply spec
#   MCP_TEST_LOG     file that gets "pid <os pid>" at start, then each line received
#   MCP_TEST_HOLD=1  ignore stdin EOF and SIGTERM
#
# A reply spec has any of:
#
#   "result" / "error"   the reply; a request with neither gets an empty result
#   "silent": true       no reply
#   "delay_ms": n        wait before replying
#   "before": [...]      notifications written before the reply
#   "pad": n             adds "pad" => n x's to the result
#   "stderr": text       written to stderr first
#   "exit": status       halt with this status instead of replying

defmodule StdioServer do
  @discover %{
    "resultType" => "complete",
    "supportedVersions" => ["2026-07-28"],
    "capabilities" => %{"tools" => %{}}
  }

  @spec main() :: no_return()
  def main do
    script = JSON.decode!(System.get_env("MCP_TEST_SCRIPT", "{}"))
    log = System.fetch_env!("MCP_TEST_LOG")
    hold? = System.get_env("MCP_TEST_HOLD") == "1"
    if hold?, do: :os.set_signal(:sigterm, :ignore)
    File.write!(log, "pid #{System.pid()}\n", [:append])
    loop(script, log, hold?)
  end

  defp loop(script, log, hold?) do
    case IO.read(:stdio, :line) do
      :eof ->
        if hold?, do: Process.sleep(:infinity), else: System.halt(0)

      line ->
        File.write!(log, line, [:append])
        handle(script, JSON.decode!(line))
        loop(script, log, hold?)
    end
  end

  defp handle(script, %{"id" => _id} = request), do: spawn(fn -> respond(script, request) end)
  defp handle(_script, _notification), do: :ok

  defp respond(script, %{"id" => id, "method" => method} = request) do
    key = "#{method}:#{request["params"]["name"]}"
    spec = script[key] || script[method] || default(method)

    prepare(spec)
    for notification <- spec["before"] || [], do: write(Map.put(notification, "jsonrpc", "2.0"))
    reply(spec, id)
  end

  defp prepare(spec) do
    if text = spec["stderr"], do: IO.write(:stderr, text)
    if status = spec["exit"], do: System.halt(status)
    if delay = spec["delay_ms"], do: Process.sleep(delay)
  end

  defp reply(%{"silent" => true}, _id), do: :ok

  defp reply(%{"error" => error}, id),
    do: write(%{"jsonrpc" => "2.0", "id" => id, "error" => error})

  defp reply(spec, id), do: write(%{"jsonrpc" => "2.0", "id" => id, "result" => result(spec)})

  defp default("server/discover"), do: %{"result" => @discover}
  defp default(_method), do: %{}

  defp result(spec) do
    result = Map.get(spec, "result", %{"resultType" => "complete"})
    if pad = spec["pad"], do: Map.put(result, "pad", String.duplicate("x", pad)), else: result
  end

  defp write(message), do: IO.write(JSON.encode!(message) <> "\n")
end

StdioServer.main()
