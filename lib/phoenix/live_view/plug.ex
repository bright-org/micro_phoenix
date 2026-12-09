defmodule Phoenix.LiveView.Plug do
  @moduledoc """
  Static HTTP renderer for LiveView modules registered via `live` routes.

  Runs the module's mount/3 and render/1 once per request and sends the
  result inside the router's root layout. There is no socket connection or
  diffing yet: each request re-runs mount/render.
  """

  def init(opts), do: opts

  def render(conn, module) do
    socket = %Phoenix.LiveView.Socket{view: module}

    connect_params = Map.merge(%{"url" => request_url(conn)}, query_params(conn.query_string))

    case module.mount(connect_params, conn.params, socket) do
      {:ok, socket} ->
        inner = live_container(module.render(socket), module)
        html = Phoenix.Controller.render_layout(conn, inner) |> Phoenix.Controller.to_resp_body()

        conn
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Plug.Conn.send_resp(200, html)

      {:stop, _socket} ->
        conn |> Plug.Conn.send_resp(500, "LiveView halted") |> Plug.Conn.halt()
    end
  end

  defp live_container(rendered, module) do
    inner =
      case rendered do
        %Phoenix.LiveView.Rendered{} = r -> Phoenix.LiveView.Rendered.to_iodata(r)
        other -> other
      end

    id = "phx-" <> timestamp_id()

    [
      {:safe,
       [
         ~s|<div id="|,
         id,
         ~s|" data-lv-root data-lv-view="|,
         inspect(module),
         ~s|">|,
         inner,
         ~s|</div>\n<script src="/assets/lv.js"></script>|
       ]}
    ]
  end

  defp timestamp_id do
    Integer.to_string(:erlang.system_time(:millisecond))
  end

  defp query_params(""), do: %{}

  defp query_params(query) do
    query
    |> :binary.split("&")
    |> Enum.reduce(%{}, fn pair, acc ->
      case :binary.split(pair, "=") do
        [key, value] -> Map.put(acc, key, value)
        [key] -> Map.put(acc, key, "")
      end
    end)
  end

  defp request_url(conn) do
    host =
      case conn.host do
        host when is_binary(host) -> host
        {a, b, c, d} -> List.to_string(:inet.ntoa({a, b, c, d}))
      end

    base = "http://#{host}:#{conn.port}#{conn.request_path}"

    case conn.query_string do
      "" -> base
      qs -> base <> "?" <> qs
    end
  end
end
