defmodule Phoenix.LiveView.Channel do
  @moduledoc """
  Handles the `lv:*` socket topics for LiveView clients.

  Wire protocol on top of `Phoenix.Socket.Transport`'s JSON 5-tuple:

    * `phx_join` payload `%{"url" => url}` → mount + render → reply
      `%{"response" => %{}, "rendered" => %{"static" => [...], "dynamic" => [...]}}`
    * `event` payload `%{"type" => t, "event" => name, "value" => v}` →
      `handle_event/3` + re-render → reply `%{"response" => %{}, "diff" => [...]}`
      (`diff` is the full list of dynamic values in this stage)
    * `heartbeat` → `%{}`
  """

  def join("lv:" <> url, _params, socket) do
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

        case view.mount(mount_params, %{}, lv_socket) do
          {:ok, lv} -> finish_join(view, lv, socket)
          {:ok, lv, _redirect} -> finish_join(view, lv, socket)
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

  defp finish_join(view, lv, socket) do
    rendered = view.render(lv)
    socket = put_live(socket, view, lv)
    {:ok, %{"response" => %{}, "rendered" => Phoenix.LiveView.Rendered.to_wire(rendered)}, socket}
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
            rendered = view.render(lv)
            socket = put_live(socket, view, lv)

            diff = Phoenix.LiveView.Rendered.to_wire(rendered)["dynamic"]
            {:reply, {:ok, %{"response" => %{}, "diff" => diff}}, socket}

          {:noreply, lv, _reply} ->
            rendered = view.render(lv)
            socket = put_live(socket, view, lv)

            diff = Phoenix.LiveView.Rendered.to_wire(rendered)["dynamic"]
            {:reply, {:ok, %{"response" => %{}, "diff" => diff}}, socket}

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

  defp put_live(socket, view, lv) do
    assigns = Map.merge(socket.assigns, %{view: view, lv: lv})
    %{socket | assigns: assigns}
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
    Map.new(params, fn {k, v} -> {to_string(k), to_string(v)} end)
  end

  defp normalize_event_value(_type, value) when is_map(value) do
    Map.new(value, fn {k, v} -> {to_string(k), to_string(v)} end)
  end

  defp normalize_event_value(_type, value), do: value
end
