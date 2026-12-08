defmodule Service.TestHttp do
  @moduledoc "A minimal HTTP/1.1 client over :gen_tcp: one request per connection, the whole response as a map."

  @spec request(:inet.port_number(), String.t(), String.t(), [{String.t(), String.t()}]) ::
          %{status: integer(), headers: %{String.t() => String.t()}, body: String.t()}
  def request(port, method, path, headers \\ []) do
    {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false])
    extra = Enum.map_join(headers, "", fn {k, v} -> "#{k}: #{v}\r\n" end)

    :ok =
      :gen_tcp.send(
        socket,
        "#{method} #{path} HTTP/1.1\r\nhost: t\r\nconnection: close\r\ncontent-length: 0\r\n#{extra}\r\n"
      )

    parse(recv_all(socket, ""))
  end

  @doc "Sends a request and returns the socket without reading, to hold a request open."
  def send_only(port, method, path) do
    {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false])

    :ok =
      :gen_tcp.send(socket, "#{method} #{path} HTTP/1.1\r\nhost: t\r\nconnection: close\r\ncontent-length: 0\r\n\r\n")

    socket
  end

  def finish(socket), do: socket |> recv_all("") |> parse()

  defp recv_all(socket, acc) do
    case :gen_tcp.recv(socket, 0, 5000) do
      {:ok, data} -> recv_all(socket, acc <> data)
      {:error, :closed} -> acc
    end
  end

  defp parse(raw) do
    [head, body] = String.split(raw, "\r\n\r\n", parts: 2)
    [status_line | header_lines] = String.split(head, "\r\n")
    ["HTTP/1.1", status | _] = String.split(status_line, " ", parts: 3)

    headers =
      Map.new(header_lines, fn line ->
        [k, v] = String.split(line, ": ", parts: 2)
        {String.downcase(k), v}
      end)

    %{status: String.to_integer(status), headers: headers, body: body}
  end
end
