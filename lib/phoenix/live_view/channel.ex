defmodule Phoenix.LiveView.Channel do
  @moduledoc """
  Handles the `lv:*` socket topics for LiveView clients.

  Wire protocol on top of `Phoenix.Socket.Transport`'s JSON 5-tuple:

    * `phx_join` payload `%{"url" => url, "session" => token (optional)}` →
      mount + render → reply
      `%{"response" => %{}, "rendered" => %{"s" => [...], "0" => ...}}`
      (upstream client wire form: `"s"` statics, decimal-string dynamic keys).
      With a session token, assigns stored from an earlier connection with the
      same token are merged back onto the mounted socket
      (`Phoenix.LiveView.SessionStore`), and each update stores them again, so
      state survives reconnects. `mount/3` receives `%{"token" => token}` as
      its session argument.
    * `event` payload `%{"type" => t, "event" => name, "value" => v}` →
      `handle_event/3` + re-render → reply
      `%{"response" => %{}, "diff" => partial map}` where `diff` holds only
      the changed dynamic keys (full re-send when statics or the dynamic
      count changed), mirroring upstream's `reply(state, ref, :ok, %{diff: diff})`.
      Unchanged re-renders reply `%{"response" => %{}}` (upstream `push_noop`).
    * `heartbeat` → `%{}`
  """

  def join("lv:" <> url, params, socket) do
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
          {:ok, lv} -> finish_join(view, restore_session(lv, token), token, socket)
          {:ok, lv, _redirect} -> finish_join(view, restore_session(lv, token), token, socket)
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
    wire = Phoenix.LiveView.Rendered.to_wire(view.render(lv))
    socket = put_live(socket, view, lv, wire)
    {:ok, %{"response" => %{}, "rendered" => wire}, socket}
  end

  def handle_in("event", %{"event" => event} = payload, socket) do
    view = Map.get(socket.assigns, :view)
    lv = Map.get(socket.assigns, :lv)

    cond do
      is_nil(view) or is_nil(lv) ->
        {:reply, {:error, %{reason: "not_mounted"}}, socket}

      not function_exported?(view, :handle_event, 3) ->
        {:reply, {:error, %{reason: "no_handle_event"}}, socket}

      true ->
        value = normalize_event_value(Map.get(payload, "type"), Map.get(payload, "value"))

        case view.handle_event(event, value, lv) do
          {:noreply, lv} ->
            finish_event(view, lv, socket)

          {:noreply, lv, _reply} ->
            finish_event(view, lv, socket)

          {:stop, _reason} ->
            {:reply, {:ok, %{}}, socket}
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
    wire = Phoenix.LiveView.Rendered.to_wire(view.render(lv))
    diff = build_diff(Map.get(socket.assigns, :rendered), wire)
    socket = put_live(socket, view, lv, wire)

    if diff == %{} do
      {:reply, {:ok, %{"response" => %{}}}, socket}
    else
      {:reply, {:ok, %{"response" => %{}, "diff" => diff}}, socket}
    end
  end

  defp build_diff(nil, wire), do: dynamics_map(wire)

  defp build_diff(old, wire) do
    cond do
      old["s"] != wire["s"] -> dynamics_map(wire)
      Map.keys(old) != Map.keys(wire) -> dynamics_map(wire)
      true -> for {key, value} <- wire, key != "s", Map.get(old, key) != value, into: %{}, do: {key, value}
    end
  end

  defp dynamics_map(wire), do: Map.delete(wire, "s")

  defp put_live(socket, view, lv, wire) do
    case Map.get(socket.assigns, :session_token) do
      token when is_binary(token) -> Phoenix.LiveView.SessionStore.put(token, lv.assigns)
      _ -> :ok
    end

    assigns = Map.merge(socket.assigns, %{view: view, lv: lv, rendered: wire})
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
