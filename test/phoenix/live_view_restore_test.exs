defmodule Phoenix.LiveView.RestoreTest do
  use ExUnit.Case

  defmodule RowComponent do
    use Phoenix.LiveComponent

    def mount(socket) do
      {:ok, assign(socket, :votes, 0)}
    end

    def render(assigns) do
      ~H"""
      <div>
        <h2>{@title}</h2>
        <button phx-click="vote" phx-target={@myself}>votes: {@votes}</button>
      </div>
      """
    end

    def handle_event("vote", _value, socket) do
      {:noreply, assign(socket, :votes, socket.assigns.votes + 1)}
    end
  end

  defmodule PostsLive do
    use Phoenix.LiveView

    def mount(_params, _session, socket) do
      {:ok, assign(socket, posts: [], typed: "")}
    end

    def render(assigns) do
      ~H"""
      <div>
        <h1>Listing</h1>
        <p>typed: {@typed}</p>
        <form phx-submit="create_post" phx-change="typed">
          <input type="text" name="title">
        </form>
        <ul>
          <li :for={post <- @posts}>
            <.live_component module={RowComponent} id={"post-#{post.id}"} title={post.title} />
          </li>
        </ul>
      </div>
      """
    end

    def handle_event("typed", %{"title" => typed}, socket) do
      {:noreply, assign(socket, :typed, typed)}
    end

    def handle_event("create_post", %{"title" => title}, socket) do
      posts = socket.assigns.posts ++ [%{id: length(socket.assigns.posts) + 1, title: title}]
      {:noreply, assign(socket, :posts, posts)}
    end
  end

  defmodule Router do
    use Phoenix.Router

    import Phoenix.LiveView.Router

    live "/live/repro", Phoenix.LiveView.RestoreTest.PostsLive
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

  test "component event on a row created after a session restore", %{port: port} do
    token = "repro-token-" <> Integer.to_string(System.unique_integer([:positive]))
    socket = connect!(port)
    join(socket, token)

    send_text(socket, ~s(["1","2","lv:/live/repro","event",{"type":"form","event":"typed","value":{"title":"one"}}]))
    assert {:ok, _} = recv_text(socket)

    send_text(socket, ~s(["1","3","lv:/live/repro","event",{"type":"form","event":"create_post","value":{"title":"one"}}]))
    assert {:ok, reply} = recv_text(socket)
    [_, "3", _, "phx_reply", %{"status" => "ok", "response" => %{"diff" => diff}}] = Jason.decode!(reply)
    cid = diff |> Map.get("c", %{}) |> Map.keys() |> List.first()
    assert is_binary(cid), "no new component in create_post diff: #{inspect(diff)}"

    send_text(socket, ~s(["1","4","lv:/live/repro","event",{"type":"click","event":"vote","value":{},"target":"#{cid}"}]))
    assert {:ok, reply} = recv_text(socket, 5_000)

    [_, "4", _, "phx_reply", %{"status" => "ok", "response" => %{"diff" => vote_diff}}] = Jason.decode!(reply)
    assert %{"c" => c} = vote_diff
    assert Map.keys(c) == [cid]

    :gen_tcp.close(socket)

    # reconnect with the same session token, then repeat the same sequence
    socket2 = connect!(port)
    rendered2 = join(socket2, token)
    assert Jason.encode!(rendered2) =~ "one"

    send_text(socket2, ~s(["1","5","lv:/live/repro","event",{"type":"form","event":"create_post","value":{"title":"two"}}]))
    assert {:ok, reply} = recv_text(socket2, 5_000)
    [_, "5", _, "phx_reply", %{"status" => "ok", "response" => %{"diff" => diff2}}] = Jason.decode!(reply)
    cid2 = diff2 |> Map.get("c", %{}) |> Map.keys() |> List.first()
    assert is_binary(cid2), "no new component in restored create_post diff: #{inspect(diff2)}"

    send_text(socket2, ~s(["1","6","lv:/live/repro","event",{"type":"click","event":"vote","value":{},"target":"#{cid2}"}]))
    assert {:ok, reply} = recv_text(socket2, 5_000)
    [_, "6", _, "phx_reply", %{"response" => %{"diff" => vote_diff2}}] = Jason.decode!(reply)
    assert %{"c" => c2} = vote_diff2
    assert Map.keys(c2) == [cid2]

    :gen_tcp.close(socket2)
  end

  defp connect!(port) do
    {:ok, socket} = connect(port, 30)
    :ok = :gen_tcp.send(socket, upgrade_request())
    {:ok, _headers, <<>>} = recv_headers(socket, <<>>)
    socket
  end

  defp join(socket, token) do
    send_text(socket, ~s(["1","1","lv:/live/repro","phx_join",{"url":"http://localhost/live/repro","session":"#{token}"}]))
    assert {:ok, reply} = recv_text(socket, 5_000)
    assert [_, "1", "lv:/live/repro", "phx_reply", %{"status" => "ok", "response" => %{"rendered" => rendered}}] = Jason.decode!(reply)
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

  defp recv_text(socket, timeout \\ 2_000) do
    with {:ok, <<0x81, marker>>} <- :gen_tcp.recv(socket, 2, timeout),
         {:ok, length} <- recv_length(socket, marker, timeout),
         {:ok, payload} <- :gen_tcp.recv(socket, length, timeout) do
      {:ok, payload}
    end
  end

  defp recv_length(_socket, length, _timeout) when length < 126, do: {:ok, length}

  defp recv_length(socket, 126, timeout) do
    with {:ok, <<length::16>>} <- :gen_tcp.recv(socket, 2, timeout), do: {:ok, length}
  end

  defp recv_length(socket, 127, timeout) do
    with {:ok, <<length::64>>} <- :gen_tcp.recv(socket, 8, timeout), do: {:ok, length}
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

  defp connect(_port, 0), do: flunk("listener did not start")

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
