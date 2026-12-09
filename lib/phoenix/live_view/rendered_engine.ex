defmodule Phoenix.LiveView.RenderedEngine do
  @moduledoc """
  EEx engine variant of `Phoenix.HTML.Engine` whose top-level template body
  compiles to `%Phoenix.LiveView.Rendered{}` (static chunks + dynamic values)
  instead of plain safe iodata.

  Nested blocks (comprehension bodies, quoted scopes) keep the HTML engine
  contract and evaluate to `{:safe, iodata}`, so each comprehension renders as
  one dynamic area.
  """

  @behaviour EEx.Engine

  @anno [generated: true]

  @doc false
  def init(_opts) do
    %{iodata: [], dynamic: [], vars_count: 0}
  end

  @doc false
  def handle_begin(state) do
    %{state | iodata: [], dynamic: []}
  end

  @doc false
  def handle_end(state) do
    %{iodata: iodata, dynamic: dynamic} = state
    safe = {:safe, Enum.reverse(iodata)}
    {:__block__, [], Enum.reverse([safe | dynamic])}
  end

  @doc false
  def handle_body(state) do
    %{iodata: iodata, dynamic: dynamic} = state
    {statics, dynamic_refs} = split_segments(Enum.reverse(iodata), "", [], [])

    rendered =
      quote do
        %Phoenix.LiveView.Rendered{
          static: unquote(Macro.escape(statics)),
          dynamic: unquote(dynamic_refs)
        }
      end

    {:__block__, [], Enum.reverse([rendered | dynamic])}
  end

  defp split_segments([], current, statics, dynamic_refs) do
    {Enum.reverse([current | statics]), Enum.reverse(dynamic_refs)}
  end

  defp split_segments([segment | rest], current, statics, dynamic_refs) do
    if is_binary(segment) do
      split_segments(rest, current <> segment, statics, dynamic_refs)
    else
      split_segments(rest, "", [current | statics], [segment | dynamic_refs])
    end
  end

  @doc false
  def handle_text(state, text) do
    handle_text(state, [], text)
  end

  @doc false
  def handle_text(state, _meta, text) do
    %{iodata: iodata} = state
    %{state | iodata: [text | iodata]}
  end

  @doc false
  def handle_expr(state, "=", ast) do
    ast = traverse(ast)
    %{iodata: iodata, dynamic: dynamic, vars_count: vars_count} = state
    var = Macro.var(:"arg#{vars_count}", __MODULE__)
    ast = quote do: unquote(var) = unquote(to_safe(ast))
    %{state | dynamic: [ast | dynamic], iodata: [var | iodata], vars_count: vars_count + 1}
  end

  def handle_expr(state, "", ast) do
    ast = traverse(ast)
    %{dynamic: dynamic} = state
    %{state | dynamic: [ast | dynamic]}
  end

  def handle_expr(state, marker, ast) do
    EEx.Engine.handle_expr(state, marker, ast)
  end

  defp to_safe(ast), do: to_safe(ast, line_from_expr(ast))

  defp line_from_expr({_, meta, _}) when is_list(meta), do: Keyword.get(meta, :line, 0)
  defp line_from_expr(_), do: 0

  defp to_safe(literal, _line)
       when is_binary(literal) or is_atom(literal) or is_number(literal) do
    literal
    |> Phoenix.HTML.Safe.to_iodata()
    |> IO.iodata_to_binary()
  end

  defp to_safe(literal, line) when is_list(literal) do
    quote line: line, do: Phoenix.HTML.Safe.List.to_iodata(unquote(literal))
  end

  defp to_safe(expr, line) do
    safe_return = quote line: line, do: data
    bin_return = quote line: line, generated: true, do: Phoenix.HTML.Engine.html_escape(bin)
    other_return = quote line: line, do: Phoenix.HTML.Safe.to_iodata(other)

    quote @anno do
      case unquote(expr) do
        {:safe, data} -> unquote(safe_return)
        bin when is_binary(bin) -> unquote(bin_return)
        %Phoenix.LiveView.Rendered{} = rendered -> unquote(quote(line: line, do: rendered))
        %Phoenix.LiveView.Component{} = component -> unquote(quote(line: line, do: component))
        other -> unquote(other_return)
      end
    end
  end

  defp traverse(expr) do
    Macro.prewalk(expr, &handle_assign/1)
  end

  defp handle_assign({:@, meta, [{name, _, atom}]}) when is_atom(name) and is_atom(atom) do
    quote line: meta[:line] || 0 do
      Phoenix.HTML.Engine.fetch_assign!(var!(assigns), unquote(name))
    end
  end

  defp handle_assign(arg), do: arg
end
