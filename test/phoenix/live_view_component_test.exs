defmodule Phoenix.LiveView.ComponentTest do
  use ExUnit.Case

  defmodule CounterComponent do
    use Phoenix.LiveComponent

    def mount(socket) do
      {:ok, assign(socket, :n, 0)}
    end

    def render(assigns) do
      ~H"""
      <span><button phx-click="bump" phx-target={@myself}>n: <%= @n %></button></span>
      """
    end

    def handle_event("bump", _value, socket) do
      {:noreply, assign(socket, :n, socket.assigns.n + 1)}
    end
  end

  defmodule PlainComponent do
    use Phoenix.LiveComponent

    def render(assigns) do
      ~H"""
      <em>plain <%= @count %></em>
      """
    end
  end

  defmodule HostLive do
    use Phoenix.LiveView

    def mount(_params, _session, socket) do
      {:ok, assign(socket, :count, 0)}
    end

    def render(assigns) do
      ~H"""
      <div>
        <p>host: <%= @count %></p>
        <.live_component module={Phoenix.LiveView.ComponentTest.CounterComponent} id="c1" count={@count} />
      </div>
      """
    end

    def handle_event("parent_inc", _value, socket) do
      {:noreply, assign(socket, :count, socket.assigns.count + 1)}
    end
  end

  defmodule FallbackLive do
    use Phoenix.LiveView

    def mount(_params, _session, socket) do
      {:ok, assign(socket, :count, 0)}
    end

    def render(assigns) do
      ~H"""
      <div>
        <p>host: <%= @count %></p>
        <.live_component module={Phoenix.LiveView.ComponentTest.PlainComponent} id="p1" count={@count} />
      </div>
      """
    end

    def handle_event("parent_inc", _value, socket) do
      {:noreply, assign(socket, :count, socket.assigns.count + 1)}
    end
  end

  defmodule Router do
    use Phoenix.Router

    import Phoenix.LiveView.Router

    live "/live/host", Phoenix.LiveView.ComponentTest.HostLive
    live "/live/fallback", Phoenix.LiveView.ComponentTest.FallbackLive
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
    {:ok, socket: socket, port: port}
  end

  test "join renders the component subtree into the c pool", %{socket: socket} do
    rendered = join(socket, "http://localhost/live/host")

    # The component occupies a dynamic slot holding its cid, and its own
    # subtree lives under "c" (upstream @components pool).
    assert %{"s" => _statics} = rendered
    cid = for({_k, v} <- rendered, is_integer(v), do: v)
    assert cid == [1]
    assert Map.has_key?(rendered, "1")
    assert rendered["0"] == "0"
    assert rendered["1"] == 1

    assert %{"c" => %{"1" => subtree}} = rendered
    assert Enum.join(subtree["s"]) =~ "n: "
    # phx-target=@myself and n are dynamic slots; the myself slot holds the
    # cid string, the n slot holds the component's own mounted state.
    assert subtree["0"] == "1"
    assert subtree["1"] == "0"
  end

  test "an event with phx-target updates only the component's own state", %{socket: socket} do
    rendered = join(socket, "http://localhost/live/host")
    %{"c" => %{"1" => before}} = rendered
    assert before["1"] == "0"

    send_text(
      socket,
      ~s(["1","3","lv:/live/host","event",{"type":"click","event":"bump","value":{},"target":"1"}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "3", "lv:/live/host", "phx_reply", %{"status" => "ok", "response" => %{"diff" => diff}}] =
             Jason.decode!(reply)

    assert %{"c" => %{"1" => after_render}} = diff
    assert after_render["1"] == "1"
    # The component's statics are unchanged and its other slots untouched,
    # so the subtree diff carries the changed dynamic only (no "s").
    assert Map.keys(after_render) == ["1"]
    # The cid slot and the parent's own dynamics are unchanged, so they are
    # not part of the diff.
    refute Map.has_key?(diff, "0")
    refute Map.has_key?(diff, "s")
  end

  test "an event with phx-target falls back to the LiveView when the component has no handle_event",
       %{socket: socket} do
    join(socket, "http://localhost/live/fallback")

    send_text(
      socket,
      ~s(["1","3","lv:/live/fallback","event",{"type":"click","event":"parent_inc","value":{},"target":"1"}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "3", "lv:/live/fallback", "phx_reply", %{"status" => "ok", "response" => %{"diff" => diff}}] =
             Jason.decode!(reply)

    assert diff["0"] == "1"
    # The component re-rendered with the updated parent attrs; its statics
    # are unchanged so only the changed dynamic is resent (no "s").
    assert diff["c"]["1"]["0"] == "1"
    refute Map.has_key?(diff["c"]["1"], "s")
  end

  test "the live route server-side-renders the component", %{port: port} do
    {:ok, body} = http_get(port, "/live/host")
    assert body =~ "n: 0"
    assert body =~ ~s(phx-target="1")
    assert body =~ "host: 0"
  end

  defp join(socket, url) do
    topic = "lv:" <> String.replace(url, "http://localhost", "")

    :ok = :gen_tcp.send(socket, upgrade_request())
    assert {:ok, _, <<>>} = recv_headers(socket, <<>>)

    send_text(socket, ~s(["1","2","#{topic}","phx_join",{"url":"#{url}"}]))
    assert {:ok, reply} = recv_text(socket)

    assert ["1", "2", ^topic, "phx_reply", %{"status" => "ok", "response" => %{"rendered" => rendered}}] =
             Jason.decode!(reply)

    rendered
  end

  defp http_get(port, path) do
    {:ok, sock} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false], 2_000)
    :ok = :gen_tcp.send(sock, "GET #{path} HTTP/1.1\r\nHost: localhost\r\n\r\n")
    collect_response(sock, <<>>)
  end

  defp collect_response(sock, acc) do
    case :gen_tcp.recv(sock, 0, 500) do
      {:ok, data} -> collect_response(sock, acc <> data)
      {:error, _} -> {:ok, acc}
    end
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

  defp connect(_port, 0), do: flunk("LiveView component test listener did not start")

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
