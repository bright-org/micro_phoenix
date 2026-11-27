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
    connect_params = %{"url" => request_url(conn)}

    case module.mount(connect_params, conn.params, socket) do
      {:ok, socket} ->
        inner = module.render(socket)
        html = Phoenix.Controller.render_layout(conn, inner) |> Phoenix.Controller.to_resp_body()

        conn
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Plug.Conn.send_resp(200, html)

      {:stop, _socket} ->
        conn |> Plug.Conn.send_resp(500, "LiveView halted") |> Plug.Conn.halt()
    end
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
