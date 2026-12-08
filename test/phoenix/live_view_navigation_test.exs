defmodule Phoenix.LiveView.NavigationTest do
  use ExUnit.Case

  defmodule NavLive do
    use Phoenix.LiveView

    def mount(params, _session, socket) do
      {:ok, assign(socket, :filter, Map.get(params, "filter", "all"))}
    end

    def handle_params(params, _url, socket) do
      {:noreply, assign(socket, :filter, Map.get(params, "filter", "all"))}
    end

    def render(assigns) do
      ~H"""
      <div>filter: <%= @filter %></div>
      <a href="/live/nav?filter={@filter}">self</a>
      """
    end
  end

  defmodule PlainLive do
    use Phoenix.LiveView

    def mount(_params, _session, socket) do
      {:ok, assign(socket, :n, 0)}
    end

    def render(assigns) do
      ~H"""
      <div>n: <%= @n %></div>
      """
    end
  end

  defmodule OtherLive do
    use Phoenix.LiveView

    def mount(_params, _session, socket) do
      {:ok, socket}
    end

    def render(assigns) do
      ~H"""
      <div>other</div>
      """
    end
  end

  defmodule Router do
    use Phoenix.Router

    import Phoenix.LiveView.Router

    live "/live/nav", Phoenix.LiveView.NavigationTest.NavLive
    live "/live/plain", Phoenix.LiveView.NavigationTest.PlainLive
    live "/live/other", Phoenix.LiveView.NavigationTest.OtherLive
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

  # A live_patch reply is a plain diff reply: no remount, no "rendered".
  test "live_patch applies handle_params and replies a diff only", %{socket: socket} do
    rendered = join(socket, "http://localhost/live/nav")
    assert rendered["0"] == "all"

    send_text(
      socket,
      ~s([\"1\",\"4\",\"lv:/live/nav\",\"live_patch\",{\"url\":\"http://localhost/live/nav?filter=done\"}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "4", "lv:/live/nav", "phx_reply",
            %{"status" => "ok", "response" => %{"diff" => diff}}] = Jason.decode!(reply)

    assert diff["0"] == "done"
  end

  test "a second live_patch diffs only the changed dynamic", %{socket: socket} do
    join(socket, "http://localhost/live/nav")

    send_text(
      socket,
      ~s([\"1\",\"4\",\"lv:/live/nav\",\"live_patch\",{\"url\":\"http://localhost/live/nav?filter=done\"}])
    )

    assert {:ok, _} = recv_text(socket)

    send_text(
      socket,
      ~s([\"1\",\"5\",\"lv:/live/nav\",\"live_patch\",{\"url\":\"http://localhost/live/nav?filter=todo\"}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "5", "lv:/live/nav", "phx_reply",
            %{"status" => "ok", "response" => %{"diff" => diff}}] = Jason.decode!(reply)

    assert diff["0"] == "todo"
    # unchanged statics are not resent
    refute Map.has_key?(diff, "s")
  end

  # Upstream: LiveView without handle_params is an error; we treat the patch
  # as a no-op and reply empty (upstream push_noop shape).
  test "live_patch on a view without handle_params replies empty", %{socket: socket} do
    join(socket, "http://localhost/live/plain")

    send_text(
      socket,
      ~s([\"1\",\"4\",\"lv:/live/plain\",\"live_patch\",{\"url\":\"http://localhost/live/plain?x=1\"}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "4", "lv:/live/plain", "phx_reply",
            %{"status" => "ok", "response" => response}] = Jason.decode!(reply)

    refute Map.has_key?(response, "diff")
    refute Map.has_key?(response, "rendered")
  end

  # Upstream replies link_redirect:true for external URLs so the client
  # falls back to full navigation. We do the same when the target resolves
  # to a different LiveView module.
  test "live_patch to another live route replies link_redirect", %{socket: socket} do
    join(socket, "http://localhost/live/nav")

    send_text(
      socket,
      ~s([\"1\",\"4\",\"lv:/live/nav\",\"live_patch\",{\"url\":\"http://localhost/live/other\"}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "4", "lv:/live/nav", "phx_reply",
            %{"status" => "ok", "response" => %{"link_redirect" => true}}] = Jason.decode!(reply)
  end

  # Redirect navigation: joining a second lv:* topic on the same connection
  # mounts the other LiveView and returns a full rendered tree.
  test "joining a second live topic mounts the other LiveView", %{socket: socket} do
    join(socket, "http://localhost/live/nav")

    send_text(socket, ~s([\"1\",\"5\",\"lv:/live/nav\",\"phx_leave\",{}]))
    assert {:ok, _} = recv_text(socket)

    send_text(
      socket,
      ~s([\"1\",\"6\",\"lv:/live/other\",\"phx_join\",{\"url\":\"http://localhost/live/other\"}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "6", "lv:/live/other", "phx_reply",
            %{"status" => "ok", "response" => %{"rendered" => rendered}}] = Jason.decode!(reply)

    # Same shared-statics contract as a first join: the root "s" is a
    # position into the response's "p" pool.
    assert is_integer(rendered["s"])
    assert Enum.join(rendered["p"][Integer.to_string(rendered["s"])]) =~ "other"
  end

  test "an HTTP deep link with query params renders the filtered state", %{port: port} do
    {:ok, body} = http_get(port, "/live/nav?filter=created")
    assert body =~ "filter: created"
    # interpolated attribute values stay inside the quoted value
    assert body =~ ~s(href="/live/nav?filter=created")

    {:ok, body} = http_get(port, "/live/nav")
    assert body =~ "filter: all"
  end

  # Reconnect keeps a session token, but a rejoin must not resurrect state
  # that contradicts the joined URL: the join's params win over the stored
  # assigns (upstream re-runs handle_params with the URL params after mount).
  test "a rejoin with a session token applies the joined URL params", %{port: port} do
    {:ok, first} = connect(port, 30)
    on_exit(fn -> :gen_tcp.close(first) end)

    :ok = :gen_tcp.send(first, upgrade_request())
    assert {:ok, _, <<>>} = recv_headers(first, <<>>)

    send_text(
      first,
      ~s(["1","2","lv:/live/nav","phx_join",{"url":"http://localhost/live/nav","session":"navtok"}])
    )

    assert {:ok, reply} = recv_text(first)

    assert ["1", "2", "lv:/live/nav", "phx_reply",
            %{"status" => "ok", "response" => %{"rendered" => rendered}}] = Jason.decode!(reply)

    assert rendered["0"] == "all"

    {:ok, second} = connect(port, 30)
    on_exit(fn -> :gen_tcp.close(second) end)

    :ok = :gen_tcp.send(second, upgrade_request())
    assert {:ok, _, <<>>} = recv_headers(second, <<>>)

    send_text(
      second,
      ~s(["1","2","lv:/live/nav","phx_join",{"url":"http://localhost/live/nav?filter=created","session":"navtok"}])
    )

    assert {:ok, reply} = recv_text(second)

    assert ["1", "2", "lv:/live/nav", "phx_reply",
            %{"status" => "ok", "response" => %{"rendered" => rejoined}}] = Jason.decode!(reply)

    assert rejoined["0"] == "created"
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

  defp join(socket, url) do
    topic = "lv:" <> String.replace(url, "http://localhost", "")

    :ok = :gen_tcp.send(socket, upgrade_request())
    assert {:ok, _, <<>>} = recv_headers(socket, <<>>)

    send_text(socket, ~s([\"1\",\"2\",\"#{topic}\",\"phx_join\",{\"url\":\"#{url}\"}]))
    assert {:ok, reply} = recv_text(socket)

    assert ["1", "2", ^topic, "phx_reply", %{"status" => "ok", "response" => %{"rendered" => rendered}}] =
             Jason.decode!(reply)

    rendered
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
