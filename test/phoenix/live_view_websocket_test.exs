defmodule Phoenix.LiveView.WebSocketTest do
  use ExUnit.Case

  defmodule CounterLive do
    use Phoenix.LiveView

    def mount(_params, _session, socket) do
      {:ok, assign(socket, :count, 0)}
    end

    def render(assigns) do
      ~H"""
      <div><button phx-click="inc">count: <%= @count %></button></div>
      """
    end

    def handle_event("inc", _value, socket) do
      {:noreply, assign(socket, :count, socket.assigns.count + 1)}
    end

    def handle_event("noop", _value, socket) do
      {:noreply, socket}
    end

    def handle_event("set_count", %{"count" => count}, socket) do
      {:noreply, assign(socket, :count, count)}
    end
  end

  defmodule Router do
    use Phoenix.Router

    import Phoenix.LiveView.Router

    live "/live/counter", Phoenix.LiveView.WebSocketTest.CounterLive
  end

  setup do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false])
    {:ok, port} = :inet.port(listener)
    :ok = :gen_tcp.close(listener)

    {:ok, pid} =
      Task.start(fn ->
        Phoenix.AtomVM.run(
          Router,
          port: port,
          static: [],
          socket: {"/live", Phoenix.LiveView.Socket}
        )
      end)

    on_exit(fn -> Process.exit(pid, :kill) end)
    {:ok, socket} = connect(port, 30)
    on_exit(fn -> :gen_tcp.close(socket) end)
    {:ok, socket: socket}
  end

  test "a live topic join replies with the rendered tree", %{socket: socket} do
    :ok = :gen_tcp.send(socket, upgrade_request())
    assert {:ok, _, <<>>} = recv_headers(socket, <<>>)

    send_text(
      socket,
      ~s(["1","2","lv:/live/counter","phx_join",{"url":"http://localhost/live/counter"}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert [
             "1",
             "2",
             "lv:/live/counter",
             "phx_reply",
             %{"status" => "ok", "response" => response}
           ] =
             Jason.decode!(reply)

    assert %{"rendered" => rendered} = response
    assert rendered["0"] == "0"
    assert Enum.join(rendered["s"]) =~ ~s(<button phx-click="inc">count: )
  end

  test "an event re-renders and replies with updated dynamics", %{socket: socket} do
    :ok = :gen_tcp.send(socket, upgrade_request())
    assert {:ok, _, <<>>} = recv_headers(socket, <<>>)

    send_text(
      socket,
      ~s(["1","2","lv:/live/counter","phx_join",{"url":"http://localhost/live/counter"}])
    )

    assert {:ok, _} = recv_text(socket)

    send_text(
      socket,
      ~s(["1","3","lv:/live/counter","event",{"type":"click","event":"inc","value":{}}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert [
             "1",
             "3",
             "lv:/live/counter",
             "phx_reply",
             %{"status" => "ok", "response" => %{"response" => %{}, "diff" => diff}}
           ] = Jason.decode!(reply)

    assert diff == %{"0" => "1"}

    send_text(
      socket,
      ~s(["1","4","lv:/live/counter","event",{"type":"click","event":"inc","value":{}}])
    )

    assert {:ok, second} = recv_text(socket)

    assert [
             "1",
             "4",
             "lv:/live/counter",
             "phx_reply",
             %{"status" => "ok", "response" => %{"diff" => second_diff}}
           ] = Jason.decode!(second)

    assert second_diff == %{"0" => "2"}
  end

  test "an event that changes nothing replies without a diff", %{socket: socket} do
    :ok = :gen_tcp.send(socket, upgrade_request())
    assert {:ok, _, <<>>} = recv_headers(socket, <<>>)

    send_text(
      socket,
      ~s(["1","2","lv:/live/counter","phx_join",{"url":"http://localhost/live/counter"}])
    )

    assert {:ok, _} = recv_text(socket)

    send_text(
      socket,
      ~s(["1","3","lv:/live/counter","event",{"type":"click","event":"noop","value":{}}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert [
             "1",
             "3",
             "lv:/live/counter",
             "phx_reply",
             %{"status" => "ok", "response" => %{"response" => response}}
           ] = Jason.decode!(reply)

    assert response == %{}
  end

  test "a form event delivers field values to the handler", %{socket: socket} do
    :ok = :gen_tcp.send(socket, upgrade_request())
    assert {:ok, _, <<>>} = recv_headers(socket, <<>>)

    send_text(
      socket,
      ~s(["1","2","lv:/live/counter","phx_join",{"url":"http://localhost/live/counter"}])
    )

    assert {:ok, _} = recv_text(socket)

    send_text(
      socket,
      ~s(["1","3","lv:/live/counter","event",{"type":"form","event":"set_count","value":{"count":"7"}}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert [
             "1",
             "3",
             "lv:/live/counter",
             "phx_reply",
             %{"status" => "ok", "response" => %{"response" => %{}, "diff" => diff}}
           ] = Jason.decode!(reply)

    assert diff == %{"0" => "7"}
  end

  test "joining a url without a live route errors without killing the connection",
       %{socket: socket} do
    :ok = :gen_tcp.send(socket, upgrade_request())
    assert {:ok, _, <<>>} = recv_headers(socket, <<>>)

    send_text(socket, ~s(["1","2","lv:/missing","phx_join",{"url":"http://localhost/missing"}]))
    assert {:ok, reply} = recv_text(socket)

    assert [
             "1",
             "2",
             "lv:/missing",
             "phx_reply",
             %{"status" => "error", "response" => %{"reason" => "no_live_route"}}
           ] = Jason.decode!(reply)

    send_text(
      socket,
      ~s(["1","3","lv:/live/counter","phx_join",{"url":"http://localhost/live/counter"}])
    )

    assert {:ok, join} = recv_text(socket)

    assert ["1", "3", "lv:/live/counter", "phx_reply", %{"status" => "ok"}] = Jason.decode!(join)
  end

  defp upgrade_request do
    "GET /live HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
  end

  defp send_text(socket, payload) do
    mask = <<1, 2, 3, 4>>

    encoded =
      payload
      |> :binary.bin_to_list()
      |> Enum.with_index()
      |> Enum.map(fn {byte, i} -> Bitwise.bxor(byte, :binary.at(mask, rem(i, 4))) end)
      |> :erlang.list_to_binary()

    length = byte_size(payload)
    header = if length < 126, do: <<0x81, 0x80 + length>>, else: <<0x81, 0xFE, length::16>>
    :gen_tcp.send(socket, <<header::binary, mask::binary, encoded::binary>>)
  end

  defp recv_text(socket) do
    with {:ok, <<0x81, marker>>} <- :gen_tcp.recv(socket, 2, 2_000),
         {:ok, length} <- recv_length(socket, marker),
         {:ok, payload} <- :gen_tcp.recv(socket, length, 2_000) do
      {:ok, payload}
    end
  end

  defp recv_length(_socket, length) when length < 126, do: {:ok, length}

  defp recv_length(socket, 126) do
    with {:ok, <<length::16>>} <- :gen_tcp.recv(socket, 2, 2_000), do: {:ok, length}
  end

  defp recv_length(socket, 127) do
    with {:ok, <<length::64>>} <- :gen_tcp.recv(socket, 8, 2_000), do: {:ok, length}
  end

  defp recv_headers(socket, acc) do
    case :binary.split(acc, "\r\n\r\n") do
      [headers, rest] ->
        {:ok, headers, rest}

      [_] ->
        {:ok, data} = :gen_tcp.recv(socket, 0, 2_000)
        recv_headers(socket, acc <> data)
    end
  end

  defp connect(_port, 0), do: flunk("LiveView WebSocket test listener did not start")

  defp connect(port, attempts) do
    case :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false], 100) do
      {:ok, socket} ->
        {:ok, socket}

      {:error, :econnrefused} ->
        Process.sleep(20)
        connect(port, attempts - 1)

      other ->
        other
    end
  end
end
