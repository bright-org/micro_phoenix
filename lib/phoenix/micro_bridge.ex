defmodule Phoenix.MicroBridge do
  @moduledoc """
  Bridges MicroPhoenix HTTP server requests to a Phoenix.Router.

  MicroPhoenix.Registry keeps a route function receiving a parsed
  %MicroPhoenix.Request{} and returns a value MicroPhoenix.Response.build/1
  accepts. This module converts such requests into a Plug.Conn, serves
  static files when configured, then dispatches through the Phoenix.Router
  so both the Phoenix.Endpoint server and the MicroPhoenix server share
  one route table.
  """

  def register(router, opts \\ []) do
    MicroPhoenix.Registry.ensure_started()
    MicroPhoenix.Registry.register_router(fn request -> dispatch(router, opts, request) end)
  end

  def dispatch(router, opts, %MicroPhoenix.Request{} = request) do
    conn = build_conn(request)
    static_opts = Keyword.get(opts, :static, [])

    case Phoenix.Static.try_serve(conn, static_opts) do
      {:ok, conn} ->
        encode(conn)

      :miss ->
        router.call(conn, Keyword.delete(opts, :static)) |> encode()
    end
  rescue
    _e in [Ecto.NoResultsError] ->
      {:error, 404}

    _e in [Ecto.CastError] ->
      {:error, 400}

    _e in [Ecto.Query.CastError] ->
      {:error, 400}

    e ->
      IO.puts(:stderr, Exception.format(:error, e, __STACKTRACE__))
      {:error, 500}
  end

  defp build_conn(%MicroPhoenix.Request{} = request) do
    %Plug.Conn{
      adapter:
        {Phoenix.Endpoint.GenTCPAdapter,
         %Phoenix.Endpoint.GenTCPAdapter{request_body: request.body}},
      method: method_to_string(request.method),
      request_path: request.path,
      path_info: Phoenix.Binary.split_trim(request.path, "/"),
      query_string: "",
      req_headers: Map.to_list(request.headers),
      params: request.params,
      query_params: request.query_params,
      body_params: request.body_params,
      scheme: :http,
      host: "localhost",
      port: 8080,
      remote_ip: {127, 0, 0, 1}
    }
  end

  defp method_to_string(method) when is_atom(method) do
    Phoenix.Binary.upcase_ascii(Atom.to_string(method))
  end

  defp encode(%Plug.Conn{adapter: {_mod, %{status: status} = adapter}}) when not is_nil(status) do
    body = to_string_body(adapter.body)
    content_type = content_type_from_headers(adapter.headers)
    {:ok, status, content_type, body}
  end

  defp encode(%Plug.Conn{}), do: {:error, 404}

  defp to_string_body(nil), do: ""
  defp to_string_body(body) when is_binary(body), do: body
  defp to_string_body(body), do: IO.iodata_to_binary(body)

  defp content_type_from_headers(headers) do
    case List.keyfind(headers, "content-type", 0) do
      {_, value} -> value |> Phoenix.Binary.split2(";") |> hd()
      nil -> "text/html"
    end
  end
end
