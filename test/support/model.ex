defmodule Pea.MCP.Test.Model do
  @moduledoc false
  # A model on the Messages wire, answered by a loopback server with one scripted
  # reply per request. The last reply repeats. Each request arrives as
  # `{:loopback_request, request}`.

  alias Pea.API.LoopbackServer

  @type reply :: {:tool_call, String.t(), String.t(), map()} | {:text, String.t()}

  @spec start([reply()]) :: Pea.Model.t()
  def start(replies) do
    scripts = Enum.map(replies, &LoopbackServer.sse(body(&1)))
    {:ok, server} = LoopbackServer.start(scripts: scripts)
    Pea.Model.new(Pea.API.LocalMessages, "scripted", base_url: server.base_url)
  end

  defp body({:tool_call, id, name, arguments}) do
    events([
      start(),
      %{
        "type" => "content_block_start",
        "index" => 0,
        "content_block" => %{"type" => "tool_use", "id" => id, "name" => name, "input" => %{}}
      },
      %{
        "type" => "content_block_delta",
        "index" => 0,
        "delta" => %{"type" => "input_json_delta", "partial_json" => JSON.encode!(arguments)}
      }
      | closing("tool_use")
    ])
  end

  defp body({:text, text}) do
    events([
      start(),
      %{
        "type" => "content_block_start",
        "index" => 0,
        "content_block" => %{"type" => "text", "text" => ""}
      },
      %{
        "type" => "content_block_delta",
        "index" => 0,
        "delta" => %{"type" => "text_delta", "text" => text}
      }
      | closing("end_turn")
    ])
  end

  defp start,
    do: %{"type" => "message_start", "message" => %{"id" => "msg_1", "role" => "assistant"}}

  defp closing(stop_reason) do
    [
      %{"type" => "content_block_stop", "index" => 0},
      %{"type" => "message_delta", "delta" => %{"stop_reason" => stop_reason}},
      %{"type" => "message_stop"}
    ]
  end

  defp events(payloads),
    do: Enum.map_join(payloads, &"event: #{&1["type"]}\ndata: #{JSON.encode!(&1)}\n\n")
end
