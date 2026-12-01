defmodule Phoenix.LiveView.AssetsTest do
  use ExUnit.Case

  defmodule CounterLive do
    use Phoenix.LiveView

    def mount(_params, _session, socket), do: {:ok, assign(socket, :count, 0)}

    def render(assigns) do
      ~H"""
      <div><button phx-click="inc">count: <%= @count %></button></div>
      """
    end
  end

  defmodule Router do
    use Phoenix.Router

    import Phoenix.LiveView.Router

    live "/live/counter", Phoenix.LiveView.AssetsTest.CounterLive
  end

  setup do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false])
    {:ok, port} = :inet.port(listener)
    :ok = :gen_tcp.close(listener)

    {:ok, pid} = Task.start(fn -> Phoenix.AtomVM.run(Router, port: port, static: []) end)
    on_exit(fn -> Process.exit(pid, :kill) end)

    {:ok, port: port}
  end

  test "GET /assets/lv.js serves the built-in client", %{port: port} do
    {:ok, status, headers, body} = request(port, "/assets/lv.js")

    assert status == 200
    assert Enum.any?(headers, fn {k, v} -> k == "content-type" and v =~ "text/javascript" end)
    assert body =~ "phx_join"
    assert body =~ "phx-click"
  end

  test "unknown paths still 404", %{port: port} do
    assert {:ok, 404, _headers, _body} = request(port, "/nope")
  end

  defp request(port, path) do
    {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false], 2_000)
    :ok = :gen_tcp.send(socket, "GET #{path} HTTP/1.1\r\nHost: localhost\r\n\r\n")
    response = recv_all(socket, <<>>)
    :gen_tcp.close(socket)

    [head | body] = :binary.split(response, "\r\n\r\n")
    [status_line | header_lines] = :binary.split(head, "\r\n", [:global])

    [_, status | _] = :binary.split(status_line, " ", [:global])
    headers = Enum.map(header_lines, fn line ->
      [k, v] = :binary.split(line, ": ")
      {String.downcase(k), String.trim(v)}
    end)

    {:ok, String.to_integer(status), headers, Enum.join(body, "\r\n\r\n")}
  end

  defp recv_all(socket, acc) do
    case :gen_tcp.recv(socket, 0, 3_000) do
      {:ok, data} -> recv_all(socket, acc <> data)
      {:error, _} -> acc
    end
  end
end
