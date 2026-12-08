defmodule Phoenix.LiveView.Channel do
  @moduledoc """
  Handles the `lv:*` socket topics for LiveView clients.

  Wire protocol on top of `Phoenix.Socket.Transport`'s JSON 5-tuple:

    * `phx_join` payload `%{"url" => url, "session" => token?}` → mount +
      render → reply `%{"response" => %{}, "rendered" => %{"s" => [...], "0" => ...}}`
      (upstream client wire form: `"s"` statics, decimal-string dynamic keys).
      The payload `url` (query included) drives routing and `mount` params,
      matching upstream's `connect_params.url`; the topic only carries
      `lv:<pathname>`. With a session token, assigns stored from an earlier
      connection with the same token are merged back onto the mounted socket,
      then `handle_params/3` runs with the joined URL's params when the view
      defines it, so URL-derived state wins. Stored assigns live in
      `Phoenix.LiveView.SessionStore`, and each update stores them again, so
      state survives reconnects. `mount/3` receives `%{"token" => token}` as
      its session argument.
    * `event` payload `%{"type" => t, "event" => name, "value" => v, "target" => cid (optional)}` →
      with a numeric `target` the event goes to that `live_component`'s
      `handle_event/3` (its own socket/assigns, see
      `Phoenix.LiveView.ComponentPool`), falling back to the LiveView when the
      component does not define `handle_event/3`. Otherwise
      `handle_event/3` + re-render → reply
      `%{"response" => %{}, "diff" => partial map}` where `diff` holds only
      the changed dynamic keys (full re-send when statics or the dynamic
      count changed), mirroring upstream's `reply(state, ref, :ok, %{diff: diff})`.
      Inside `diff`, the `"c"` component pool is partial per cid: only the
      changed component's changed dynamics, without `"s"` unless that
      component's statics changed or its cid is new.
      Unchanged re-renders reply `%{"response" => %{}}` (upstream `push_noop`).
    * `live_patch` payload `%{"url" => url}` → live navigation on the current
      page. When the URL still resolves to the mounted LiveView,
      `handle_params/3` runs on the existing socket (no remount) and the
      reply is the same partial-diff form as `event`. Otherwise the reply is
      `%{"link_redirect" => true}` (client falls back to navigation).
    * `heartbeat` → `%{}`
  """

  def join("lv:" <> topic_url, params, socket) do
    url =
      case params do
        %{"url" => url} when is_binary(url) -> url
        _ -> topic_url
      end

    router = socket.opts[:router]
    path = extract_path(url)

    case Phoenix.Router.__live_for__(router, path) do
      {:ok, view, path_params} ->
        lv_socket = %Phoenix.LiveView.Socket{
          id: generate_id(),
          origin: url,
          view: view,
          endpoint: socket.opts[:endpoint]
        }

        mount_params = Map.merge(query_params(url), normalize_params(path_params))
        token = session_token(params)
        session = if token, do: %{"token" => token}, else: %{}

        case view.mount(mount_params, session, lv_socket) do
          {:ok, lv} -> finish_join(view, after_restore(view, lv, mount_params, url, token), token, socket)
          {:ok, lv, _redirect} ->
            finish_join(view, after_restore(view, lv, mount_params, url, token), token, socket)
          {:stop, _reason} -> {:error, %{reason: "mount_stopped"}}
          {:error, reason} -> {:error, %{reason: "mount_error: #{inspect(reason)}"}}
        end

      :error ->
        {:error, %{reason: "no_live_route"}}
    end
  end

  def join(_topic, _params, _socket) do
    {:error, %{reason: "unmatched_topic"}}
  end

  defp finish_join(view, lv, token, socket) do
    socket = %{socket | assigns: Map.merge(socket.assigns, %{session_token: token})}
    {wire, pool} = Phoenix.LiveView.Rendered.to_wire(view.render(lv), Phoenix.LiveView.ComponentPool.new())
    socket = put_live(socket, view, lv, wire, pool)
    {:ok, %{"response" => %{}, "rendered" => Phoenix.LiveView.Rendered.share_statics(wire)}, socket}
  end

  def handle_in("event", %{"event" => event} = payload, socket) do
    view = Map.get(socket.assigns, :view)
    lv = Map.get(socket.assigns, :lv)

    cond do
      is_nil(view) or is_nil(lv) ->
        {:reply, {:error, %{reason: "not_mounted"}}, socket}

      true ->
        value = normalize_event_value(Map.get(payload, "type"), Map.get(payload, "value"))

        case dispatch_target_event(payload, socket, event, value) do
          {:component, pool} ->
            finish_event(view, lv, socket, pool)

          :view ->
            if function_exported?(view, :handle_event, 3) do
              case view.handle_event(event, value, lv) do
                {:noreply, lv} ->
                  finish_event(view, lv, socket)

                {:noreply, lv, _reply} ->
                  finish_event(view, lv, socket)

                {:stop, _reason} ->
                  {:reply, {:ok, %{}}, socket}
              end
            else
              {:reply, {:error, %{reason: "no_handle_event"}}, socket}
            end
        end
    end
  end

  # An event with a numeric phx-target routes to the component pool first,
  # like upstream dispatching by `cid` from the event payload's target.
  defp dispatch_target_event(payload, socket, event, value) do
    pool = Map.get(socket.assigns, :pool)

    case parse_cid(Map.get(payload, "target")) do
      {:ok, cid} -> Phoenix.LiveView.ComponentPool.handle_event(pool, cid, event, value)
      :error -> :view
    end
  end

  defp parse_cid(nil), do: :error
  defp parse_cid(cid) when is_integer(cid), do: {:ok, cid}

  # Manual digit parse: Integer.parse/1 is not guaranteed to resolve on
  # AtomVM, and phx-target values are always unsigned decimal strings.
  defp parse_cid(text) when is_binary(text), do: parse_digits(text, 0, false)
  defp parse_cid(_), do: :error

  defp parse_digits(<<>>, acc, true), do: {:ok, acc}
  defp parse_digits(<<>>, _acc, false), do: :error
  defp parse_digits(<<digit, rest::binary>>, acc, _seen) when digit in ?0..?9,
    do: parse_digits(rest, acc * 10 + (digit - ?0), true)

  defp parse_digits(_rest, _acc, _seen), do: :error

  def handle_in("live_patch", %{"url" => url}, socket) do
    view = Map.get(socket.assigns, :view)
    lv = Map.get(socket.assigns, :lv)
    router = socket.opts[:router]

    cond do
      is_nil(view) or is_nil(lv) ->
        {:reply, {:error, %{reason: "not_mounted"}}, socket}

      true ->
        case Phoenix.Router.__live_for__(router, extract_path(url)) do
          {:ok, ^view, path_params} ->
            params = Map.merge(query_params(url), normalize_params(path_params))
            lv = %{lv | origin: url}
            lv = call_handle_params(view, params, url, lv)

            finish_event(view, lv, socket)

          _other ->
            {:reply, {:ok, %{"link_redirect" => true}}, socket}
        end
    end
  end

  def handle_in("heartbeat", _payload, socket) do
    {:reply, {:ok, %{}}, socket}
  end

  def handle_in(_event, _payload, socket) do
    {:reply, {:error, %{reason: "unknown_event"}}, socket}
  end

  defp finish_event(view, lv, socket) do
    finish_event(view, lv, socket, Map.get(socket.assigns, :pool))
  end

  defp finish_event(view, lv, socket, pool) do
    pool = pool || Phoenix.LiveView.ComponentPool.new()
    {wire, pool} = Phoenix.LiveView.Rendered.to_wire(view.render(lv), pool)
    pool = Phoenix.LiveView.ComponentPool.prune(pool, wire)
    diff = build_diff(Map.get(socket.assigns, :rendered), wire)
    diff = Phoenix.LiveView.Rendered.share_statics(diff)
    socket = put_live(socket, view, lv, wire, pool)

    if diff == %{} do
      {:reply, {:ok, %{"response" => %{}}}, socket}
    else
      {:reply, {:ok, %{"response" => %{}, "diff" => diff}}, socket}
    end
  end

  defp build_diff(nil, wire), do: Phoenix.LiveView.Rendered.share_statics(wire)

  defp build_diff(old, wire) do
    cond do
      old["s"] != wire["s"] -> wire
      Map.keys(old) != Map.keys(wire) -> dynamics_map(wire)
      true -> diff_rendered(old, wire)
    end
  end

  # Partial diff of one wire map (the LiveView tree or a component subtree):
  # changed dynamic keys only. The `"c"` pool recurses per cid, so an event
  # on one component keeps other subtrees out of the reply. A component's
  # `"s"` is resent only when its statics changed or the cid is new — the
  # client already holds the previous statics (upstream `Diff` behaves the
  # same way).
  defp diff_rendered(old, wire) do
    Enum.reduce(wire, %{}, fn
      {"s", _statics}, acc ->
        acc

      {"c", new_pool}, acc ->
        pool_diff = diff_pools(Map.get(old, "c", %{}), new_pool)
        if pool_diff == %{}, do: acc, else: Map.put(acc, "c", pool_diff)

      {kkey, kvalue}, acc ->
        case {Map.get(old, kkey), kvalue} do
          {previous, new} when is_map(previous) and is_map_key(previous, "k") and is_map_key(new, "k") ->
            # Keyed comprehension slot: per-position element diffs only
            # (upstream `traverse_keyed`/`process_keyed` emits changed
            # entries plus `@keyed_count`; unchanged positions are not
            # resent and positions past the new count are dropped client
            # side). Our element statics are inferred by cross-element
            # comparison, so adding or removing rows can move the
            # static/dynamic boundary; when the element-map shape changes
            # (or statics differ) the slot is resent whole and the client
            # replaces it.
            if previous["s"] != new["s"] or
                 not keyed_shapes_stable?(Map.fetch!(previous, "k"), Map.fetch!(new, "k")) do
              Map.put(acc, kkey, kvalue)
            else
              keyed = keyed_diff(Map.fetch!(previous, "k"), Map.fetch!(new, "k"))
              if keyed == %{}, do: acc, else: Map.put(acc, kkey, %{"k" => keyed})
            end

          {same, same} ->
            acc

          {_, new} ->
            Map.put(acc, kkey, new)
        end
    end)
  end

  defp keyed_shapes_stable?(old_keyed, new_keyed) do
    Enum.all?(new_keyed, fn
      {"kc", _count} ->
        true

      {position, new_element} ->
        case Map.get(old_keyed, position) do
          nil ->
            true

          old_element when is_map(old_element) and is_map(new_element) ->
            Map.keys(old_element) == Map.keys(new_element)

          _old_element ->
            false
        end
    end)
  end

  defp keyed_diff(old_keyed, new_keyed) do
    base =
      if Map.get(old_keyed, "kc") == Map.fetch!(new_keyed, "kc") do
        %{}
      else
        %{"kc" => Map.fetch!(new_keyed, "kc")}
      end

    Enum.reduce(new_keyed, base, fn
      {"kc", _count}, acc ->
        acc

      {position, new_element}, acc ->
        case Map.get(old_keyed, position) do
          ^new_element ->
            acc

          nil ->
            Map.put(acc, position, new_element)

          old_element when is_map(old_element) and is_map(new_element) ->
            element_diff =
              for {slot, value} <- new_element, Map.get(old_element, slot) != value, into: %{} do
                {slot, value}
              end

            if element_diff == %{}, do: acc, else: Map.put(acc, position, element_diff)

          _ ->
            Map.put(acc, position, new_element)
        end
    end)
  end

  defp diff_pools(old_pool, new_pool) do
    Enum.reduce(new_pool, %{}, fn {cid, subtree}, acc ->
      case Map.fetch(old_pool, cid) do
        :error ->
          Map.put(acc, cid, subtree)

        {:ok, previous} ->
          if previous["s"] != subtree["s"] do
            Map.put(acc, cid, subtree)
          else
            sub_diff = diff_rendered(previous, subtree)
            if sub_diff == %{}, do: acc, else: Map.put(acc, cid, sub_diff)
          end
      end
    end)
  end

  defp dynamics_map(wire), do: Map.delete(wire, "s")

  defp put_live(socket, view, lv, wire, pool) do
    case Map.get(socket.assigns, :session_token) do
      token when is_binary(token) -> Phoenix.LiveView.SessionStore.put(token, lv.assigns)
      _ -> :ok
    end

    assigns = Map.merge(socket.assigns, %{view: view, lv: lv, rendered: wire, pool: pool})
    %{socket | assigns: assigns}
  end

  defp session_token(params) when is_map(params) do
    case Map.get(params, "session") do
      token when is_binary(token) -> token
      _ -> nil
    end
  end

  defp session_token(_params), do: nil

  defp restore_session(lv, nil), do: lv

  defp restore_session(lv, token) do
    case Phoenix.LiveView.SessionStore.fetch(token) do
      {:ok, assigns} -> %{lv | assigns: Map.merge(lv.assigns, assigns)}
      :miss -> lv
    end
  end

  defp after_restore(view, lv, params, url, token) do
    lv = restore_session(lv, token)
    call_handle_params(view, params, url, lv)
  end

  defp call_handle_params(view, params, url, lv) do
    if function_exported?(view, :handle_params, 3) do
      case view.handle_params(params, url, lv) do
        {:noreply, next} -> next
        {:noreply, next, _opts} -> next
        _other -> lv
      end
    else
      lv
    end
  end

  defp generate_id do
    Integer.to_string(:erlang.system_time(:millisecond))
  end

  defp extract_path(url) do
    without_scheme =
      case :binary.split(url, "://") do
        [_scheme, rest] -> rest
        [_only] -> url
      end

    with_path =
      case :binary.split(without_scheme, "/") do
        [_host | rest] -> "/" <> Enum.join(rest, "/")
        [_only] -> "/"
      end

    with_path
    |> :binary.split("#")
    |> hd()
    |> :binary.split("?")
    |> hd()
  end

  defp query_params(url) do
    case :binary.split(url, "?") do
      [_only] ->
        %{}

      [_before, query] ->
        query
        |> :binary.split("#")
        |> hd()
        |> :binary.split("&")
        |> Enum.reduce(%{}, fn pair, acc ->
          case :binary.split(pair, "=") do
            [key, value] -> Map.put(acc, key, value)
            [key] -> Map.put(acc, key, "")
          end
        end)
    end
  end

  defp normalize_params(params) do
    params
    |> Enum.map(fn {k, v} -> {to_string(k), to_string(v)} end)
    |> Map.new()
  end

  defp normalize_event_value(_type, value) when is_map(value) do
    value
    |> Enum.map(fn {k, v} -> {to_string(k), to_string(v)} end)
    |> Map.new()
  end

  defp normalize_event_value(_type, value), do: value
end
