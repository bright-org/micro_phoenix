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

  defmodule InnerComponent do
    use Phoenix.LiveComponent

    def mount(socket) do
      {:ok, assign(socket, :m, 0)}
    end

    def render(assigns) do
      ~H"""
      <i><button phx-click="inner_bump" phx-target={@myself}>m: <%= @m %></button></i>
      """
    end

    def handle_event("inner_bump", _value, socket) do
      {:noreply, assign(socket, :m, socket.assigns.m + 1)}
    end
  end

  defmodule OuterComponent do
    use Phoenix.LiveComponent

    def mount(socket) do
      {:ok, assign(socket, :n, 0)}
    end

    def render(assigns) do
      ~H"""
      <span><button phx-click="bump" phx-target={@myself}>n: <%= @n %></button><.live_component module={Phoenix.LiveView.ComponentTest.InnerComponent} id="inner" /></span>
      """
    end

    def handle_event("bump", _value, socket) do
      {:noreply, assign(socket, :n, socket.assigns.n + 1)}
    end
  end

  defmodule NestedLive do
    use Phoenix.LiveView

    def mount(_params, _session, socket) do
      {:ok, assign(socket, :count, 0)}
    end

    def render(assigns) do
      ~H"""
      <div>
        <p>host: <%= @count %></p>
        <.live_component module={Phoenix.LiveView.ComponentTest.OuterComponent} id="outer" />
      </div>
      """
    end
  end

  defmodule TwoComponentsLive do
    use Phoenix.LiveView

    def mount(_params, _session, socket) do
      {:ok, assign(socket, :count, 0)}
    end

    def render(assigns) do
      ~H"""
      <div>
        <p>host: <%= @count %></p>
        <.live_component module={Phoenix.LiveView.ComponentTest.CounterComponent} id="a" />
        <.live_component module={Phoenix.LiveView.ComponentTest.CounterComponent} id="b" />
      </div>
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

  defmodule NestedTwiceLive do
    use Phoenix.LiveView

    def mount(_params, _session, socket) do
      {:ok, socket}
    end

    def render(assigns) do
      ~H"""
      <div>
        <.live_component module={Phoenix.LiveView.ComponentTest.OuterComponent} id="o1" />
        <.live_component module={Phoenix.LiveView.ComponentTest.OuterComponent} id="o2" />
      </div>
      """
    end
  end

  defmodule ListLive do
    use Phoenix.LiveView

    def mount(_params, _session, socket) do
      {:ok, assign(socket, items: ["a", "b"], count: 0)}
    end

    def render(assigns) do
      ~H"""
      <div>
        <p><button phx-click="inc">count: {@count}</button></p>
        <%= for item <- @items do %>
          <span>item {item}</span>
          <.live_component module={Phoenix.LiveView.ComponentTest.CounterComponent} id={"row-#{item}"} />
        <% end %>
      </div>
      """
    end

    def handle_event("inc", _value, socket) do
      {:noreply, assign(socket, :count, socket.assigns.count + 1)}
    end

    def handle_event("add_item", _value, socket) do
      {:noreply, assign(socket, :items, socket.assigns.items ++ ["d"])}
    end

    def handle_event("remove_item", _value, socket) do
      {:noreply, assign(socket, :items, socket.assigns.items -- ["a"])}
    end

    def handle_event("restore_item", _value, socket) do
      {:noreply, assign(socket, :items, ["a"] ++ socket.assigns.items)}
    end
  end

  defmodule Router do
    use Phoenix.Router

    import Phoenix.LiveView.Router

    live "/live/host", Phoenix.LiveView.ComponentTest.HostLive
    live "/live/fallback", Phoenix.LiveView.ComponentTest.FallbackLive
    live "/live/nested", Phoenix.LiveView.ComponentTest.NestedLive
    live "/live/two", Phoenix.LiveView.ComponentTest.TwoComponentsLive
    live "/live/nested-twice", Phoenix.LiveView.ComponentTest.NestedTwiceLive
    live "/live/list", Phoenix.LiveView.ComponentTest.ListLive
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
    # subtree lives under "c" (upstream @components pool). Statics are
    # shared: every "s" is a position into the root "p" pool.
    assert is_integer(rendered["s"])
    cid = for({k, v} <- rendered, k not in ["s", "p"], is_integer(v), do: v)
    assert cid == [1]
    assert Map.has_key?(rendered, "1")
    assert rendered["0"] == "0"
    assert rendered["1"] == 1

    assert %{"c" => %{"1" => subtree}} = rendered
    assert Enum.join(rendered["p"][Integer.to_string(subtree["s"])]) =~ "n: "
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

  test "a nested live_component mounts into its parent component subtree", %{socket: socket} do
    rendered = join(socket, "http://localhost/live/nested")

    # The outer component gets cid 1; the inner one is rendered while the
    # outer template is converted, so it lands in the pool threaded through
    # the outer subtree under its own "c" key.
    outer = rendered["c"]["1"]
    assert outer["0"] == "1"
    assert outer["1"] == "0"

    inner = outer["c"]["2"]
    assert inner["0"] == "2"
    assert inner["1"] == "0"
  end

  test "an event targeting the nested component diffs only inside the outer subtree", %{socket: socket} do
    join(socket, "http://localhost/live/nested")

    send_text(
      socket,
      ~s(["1","3","lv:/live/nested","event",{"type":"click","event":"inner_bump","value":{},"target":"2"}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "3", "lv:/live/nested", "phx_reply", %{"status" => "ok", "response" => %{"diff" => diff}}] =
             Jason.decode!(reply)

    outer_diff = diff["c"]["1"]
    inner_diff = outer_diff["c"]["2"]
    assert inner_diff["1"] == "1"
    # Only the inner changed dynamic is on the wire: no statics at any
    # level, no untouched slots, the host untouched.
    assert Map.keys(diff) == ["c"]
    assert Map.keys(diff["c"]) == ["1"]
    assert Map.keys(outer_diff) == ["c"]
    assert Map.keys(inner_diff) == ["1"]
    refute Map.has_key?(diff, "s")
  end

  test "sibling components get distinct cids and events stay isolated", %{socket: socket} do
    rendered = join(socket, "http://localhost/live/two")

    assert Map.keys(rendered["c"]) == ["1", "2"]
    assert rendered["c"]["1"]["1"] == "0"
    assert rendered["c"]["2"]["1"] == "0"

    send_text(
      socket,
      ~s(["1","3","lv:/live/two","event",{"type":"click","event":"bump","value":{},"target":"2"}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "3", "lv:/live/two", "phx_reply", %{"status" => "ok", "response" => %{"diff" => diff}}] =
             Jason.decode!(reply)

    # Only the targeted sibling appears in the diff; the other component
    # keeps its cid and is not re-sent.
    assert Map.keys(diff["c"]) == ["2"]
    assert diff["c"]["2"]["1"] == "1"
    refute Map.has_key?(diff["c"]["2"], "s")
    refute Map.has_key?(diff, "s")
  end

  test "identical templates share one statics entry through the p pool", %{socket: socket} do
    rendered = join(socket, "http://localhost/live/two")

    # Upstream maybe_share_template: full-render "s" values are integer
    # positions and each distinct statics set rides once under a root "p"
    # pool attached to the render.
    assert %{"c" => %{"1" => first, "2" => second}} = rendered
    assert is_integer(rendered["s"])
    assert is_integer(first["s"])
    # The two siblings render the same component template, so both
    # subtrees reference one shared position...
    assert first["s"] == second["s"]
    # ...while the host template keeps its own position.
    assert rendered["s"] != first["s"]

    pool = rendered["p"]

    assert Enum.sort(Map.keys(pool)) ==
             Enum.sort([Integer.to_string(rendered["s"]), Integer.to_string(first["s"])])

    assert Enum.join(pool[Integer.to_string(first["s"])]) =~ "n: "
    # Each position carries its statics exactly once.
    assert Enum.uniq(Map.values(pool)) == Map.values(pool)
  end

  test "the live route server-side-renders nested and sibling components", %{port: port} do
    {:ok, body} = http_get(port, "/live/nested")
    assert body =~ "n: 0"
    assert body =~ "m: 0"
    assert body =~ ~s(phx-target="1")
    assert body =~ ~s(phx-target="2")

    {:ok, body} = http_get(port, "/live/two")
    assert body =~ ~s(phx-target="1")
    assert body =~ ~s(phx-target="2")
    assert body =~ "n: 0"
  end

  test "components with the same module and id share one cid across parents", %{socket: socket} do
    rendered = join(socket, "http://localhost/live/nested-twice")

    # ids identify a component per connection (upstream semantics), so both
    # parents embed the same inner cid and it holds one shared state.
    assert Map.keys(rendered["c"]) == ["1", "3"]
    assert rendered["c"]["1"]["c"]["2"]["1"] == "0"
    assert rendered["c"]["3"]["c"]["2"]["1"] == "0"

    send_text(
      socket,
      ~s(["1","3","lv:/live/nested-twice","event",{"type":"click","event":"inner_bump","value":{},"target":"2"}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "3", "lv:/live/nested-twice", "phx_reply", %{"status" => "ok", "response" => %{"diff" => diff}}] =
             Jason.decode!(reply)

    # The shared state changed, so the copies embedded in both parent
    # subtrees carry the new value; nothing else is on the wire.
    assert get_in(diff, ["c", "1", "c", "2", "1"]) == "1"
    assert get_in(diff, ["c", "3", "c", "2", "1"]) == "1"
    refute get_in(diff, ["c", "1", "c", "2", "s"])
    refute get_in(diff, ["c", "1", "s"])
    refute get_in(diff, ["c", "3", "s"])
  end

  test "live_components inside a for-comprehension render one per item", %{socket: socket} do
    rendered = join(socket, "http://localhost/live/list")

    assert Map.keys(rendered["c"]) == ["1", "2"]

    # The comprehension is a keyed slot: shared element statics under "s"
    # (pooled) and per-position element dynamics under "k" with "kc".
    list_key = keyed_slot_key(rendered)
    assert list_key
    slot = rendered[list_key]
    assert slot["k"]["kc"] == 2
    assert slot["k"]["0"] == %{"0" => "a", "1" => 1}
    assert slot["k"]["1"] == %{"0" => "b", "1" => 2}
    assert rendered["c"]["1"]["1"] == "0"
    assert rendered["c"]["2"]["1"] == "0"

    # Element statics are shared through the root "p" pool exactly like
    # component statics are.
    assert is_integer(slot["s"])
    assert Enum.join(rendered["p"][Integer.to_string(slot["s"])]) =~ "item "

    # Both rows render the same component template, so their subtrees
    # reference one shared statics position in the root "p" pool
    # (upstream maybe_share_template) instead of inlining statics.
    assert is_integer(rendered["c"]["1"]["s"])
    assert rendered["c"]["1"]["s"] == rendered["c"]["2"]["s"]
    assert Enum.join(rendered["p"][Integer.to_string(rendered["c"]["1"]["s"])]) =~ "n: "
  end

  test "an event targeting a list item diffs only that item's cid", %{socket: socket} do
    join(socket, "http://localhost/live/list")

    send_text(
      socket,
      ~s(["1","3","lv:/live/list","event",{"type":"click","event":"bump","value":{},"target":"2"}])
    )

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "3", "lv:/live/list", "phx_reply", %{"status" => "ok", "response" => %{"diff" => diff}}] =
             Jason.decode!(reply)

    # Only the clicked component's changed dynamic; no list re-send, no
    # statics, no untouched cids.
    assert diff == %{"c" => %{"2" => %{"1" => "1"}}}
  end

  test "adding a list item re-sends only the list value and the new component", %{socket: socket} do
    join(socket, "http://localhost/live/list")

    send_text(socket, ~s(["1","3","lv:/live/list","event",{"type":"click","event":"add_item","value":{}}]))

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "3", "lv:/live/list", "phx_reply", %{"status" => "ok", "response" => %{"diff" => diff}}] =
             Jason.decode!(reply)

    # Keyed diff: only the new position's element dynamics and the updated
    # "kc" ship; unchanged positions and the element statics do not. Only
    # the new component's subtree follows; existing components keep cids.
    list_key = keyed_slot_key(diff)
    assert list_key
    refute Map.has_key?(diff[list_key], "s")
    assert diff[list_key]["k"] == %{"kc" => 3, "2" => %{"0" => "d", "1" => 3}}

    assert Map.keys(diff["c"]) == ["3"]
    assert diff["c"]["3"]["1"] == "0"
    refute Map.has_key?(diff, "s")

    # The new subtree's statics match the existing rows', so it ships as a
    # pool reference under the diff's "p" instead of a second copy.
    assert is_integer(diff["c"]["3"]["s"])
    assert Enum.join(diff["p"][Integer.to_string(diff["c"]["3"]["s"])]) =~ "n: "
  end

  test "removing a list item re-sends the list value without the removed cid", %{socket: socket} do
    join(socket, "http://localhost/live/list")

    send_text(socket, ~s(["1","3","lv:/live/list","event",{"type":"click","event":"remove_item","value":{}}]))

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "3", "lv:/live/list", "phx_reply", %{"status" => "ok", "response" => %{"diff" => diff}}] =
             Jason.decode!(reply)

    # Keyed diff: "kc" drops and positions at or past it are removed
    # client side (no deletion marker — upstream is the same, diff.ex:357).
    # Shrinking to one row moves the static/dynamic boundary inside the
    # element (element statics are inferred by cross-element comparison),
    # so the shape guard resends the slot whole and the client replaces
    # it — with a single row the text becomes part of the element
    # statics. Untouched component subtrees are still not re-sent.
    list_key = keyed_slot_key(diff)
    assert list_key
    assert diff[list_key]["k"] == %{"kc" => 1, "0" => %{"0" => 2}}
    slot_statics = diff[list_key]["s"]
    statics =
      if is_integer(slot_statics),
        do: diff["p"][Integer.to_string(slot_statics)],
        else: slot_statics

    assert Enum.join(statics) =~ "item "
    refute Map.has_key?(diff, "c")
    refute Map.has_key?(diff, "s")
  end

  test "a removed component is garbage collected and re-adding the same id re-mounts fresh", %{socket: socket} do
    join(socket, "http://localhost/live/list")

    send_text(
      socket,
      ~s(["1","3","lv:/live/list","event",{"type":"click","event":"bump","value":{},"target":"1"}])
    )

    assert {:ok, _reply} = recv_text(socket)

    send_text(socket, ~s(["1","3","lv:/live/list","event",{"type":"click","event":"remove_item","value":{}}]))

    assert {:ok, _reply} = recv_text(socket)

    send_text(socket, ~s(["1","3","lv:/live/list","event",{"type":"click","event":"restore_item","value":{}}]))

    assert {:ok, reply} = recv_text(socket)

    assert ["1", "3", "lv:/live/list", "phx_reply", %{"status" => "ok", "response" => %{"diff" => diff}}] =
             Jason.decode!(reply)

    # The tree stopped referencing cid 1, so the pool dropped it (upstream's
    # mark/sweep equivalent, diff.ex:340/diff.ex:357). Re-adding the same
    # component id therefore takes a fresh cid with a fresh mount, and does
    # not resurrect the bumped state.
    list_key = keyed_slot_key(diff)
    assert list_key
    # Going through a single-element intermediate changed the element statics
    # boundary, so the shape guard resends the slot whole on restore. Both
    # rows get fresh cids (the dropped one never comes back).
    assert diff[list_key]["k"] == %{
             "kc" => 2,
             "0" => %{"0" => "a", "1" => 3},
             "1" => %{"0" => "b", "1" => 2}
           }

    assert Map.has_key?(diff, "c")
    refute Map.has_key?(diff["c"], "1")
  end

  test "the live route server-side-renders list components", %{port: port} do
    {:ok, body} = http_get(port, "/live/list")
    [pos_a] = :binary.matches(body, "item a")
    [pos_b] = :binary.matches(body, "item b")
    [pos_t1] = :binary.matches(body, ~s(phx-target="1"))
    [pos_t2] = :binary.matches(body, ~s(phx-target="2"))
    assert pos_a < pos_t1
    assert pos_t1 < pos_b
    assert pos_b < pos_t2
  end

  defp keyed_slot_key(wire) do
    Enum.find(Map.keys(wire), fn k ->
      k != "c" and k != "s" and k != "p" and is_map(wire[k]) and Map.has_key?(wire[k], "k")
    end)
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
