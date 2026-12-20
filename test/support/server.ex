defmodule Pea.MCP.Test.Server do
  @moduledoc false
  # A loopback MCP server for tests. It replies to each request with the next
  # scripted reply, filling in the request's own id. The last reply repeats.
  #
  #     {:ok, url} = Pea.MCP.Test.Server.start([{:result, %{"tools" => []}}])
  #
  # Each request is sent to the starting process as
  # `{:sent, %{headers: %{name => value}, body: decoded_json}}`.

  @type reply :: {:result, map()} | {:error, map()}

  @spec start([reply()]) :: {:ok, String.t()}
  def start([_ | _] = replies) do
    test = self()

    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listen)
    pid = spawn_link(fn -> accept(listen, test, replies) end)
    :ok = :gen_tcp.controlling_process(listen, pid)
    {:ok, "http://127.0.0.1:#{port}/mcp"}
  end

  defp accept(listen, test, [reply | rest] = replies) do
    case :gen_tcp.accept(listen) do
      {:ok, socket} ->
        {:ok, request} = read(socket, <<>>)
        send(test, {:sent, request})
        body = encode(reply, request.body["id"])

        head =
          "HTTP/1.1 200 OK\r\nconnection: close\r\ncontent-type: application/json\r\n" <>
            "content-length: #{byte_size(body)}\r\n\r\n"

        :ok = :gen_tcp.send(socket, head <> body)
        :ok = :gen_tcp.close(socket)
        accept(listen, test, if(rest == [], do: replies, else: rest))

      {:error, :closed} ->
        :ok
    end
  end

  defp encode({:result, result}, id),
    do: JSON.encode!(%{"jsonrpc" => "2.0", "id" => id, "result" => result})

  defp encode({:error, error}, id),
    do: JSON.encode!(%{"jsonrpc" => "2.0", "id" => id, "error" => error})

  defp read(socket, acc) do
    case :binary.split(acc, "\r\n\r\n") do
      [head, body] ->
        [_request_line | lines] = String.split(head, "\r\n")
        headers = Map.new(lines, &header/1)
        length = String.to_integer(Map.get(headers, "content-length", "0"))
        {:ok, body} = read_body(socket, body, length)
        {:ok, %{headers: headers, body: JSON.decode!(body)}}

      [_incomplete] ->
        {:ok, data} = :gen_tcp.recv(socket, 0, 5_000)
        read(socket, acc <> data)
    end
  end

  defp header(line) do
    [name, value] = String.split(line, ":", parts: 2)
    {String.downcase(name), String.trim(value)}
  end

  defp read_body(_socket, acc, length) when byte_size(acc) >= length, do: {:ok, acc}

  defp read_body(socket, acc, length) do
    {:ok, data} = :gen_tcp.recv(socket, 0, 5_000)
    read_body(socket, acc <> data, length)
  end
end
