defmodule Phoenix.LiveView.Rendered do
  @moduledoc """
  Static/dynamic split template result, mirroring upstream
  `Phoenix.LiveView.Rendered` in shape (no fingerprint, no per-key diff yet).

  `static` holds `length(dynamic) + 1` literal HTML chunks. `dynamic` holds
  the runtime-rendered values (iodata) for each interpolation site, in
  document order. Function components (`Phoenix.LiveView.Rendered` values)
  are inlined into the parent by `expand/1`, like upstream's diff traversal;
  `Phoenix.LiveView.Component` markers become cid lookups into the `"c"` pool.

  `to_iodata/1` renders the initial server-side HTML through the same
  `to_wire/2` path (components mounted through the pool), emitting plain
  values without comment anchors; our lv.js re-renders from the joined
  wire instead of patching in place.

  `to_wire/2` emits the upstream client wire form: a map with `"s"` for the
  static list and decimal-string keys `"0".."n-1"` for each dynamic value.
  Components occupy a dynamic slot holding their integer cid and their
  subtree lives under the `"c"` key. Later diffs are partial maps of the
  same shape that the client merges.
  """

  defstruct [:static, :dynamic]

  @doc """
  Inlines nested `Rendered` trees into the parent, concatenating the
  surrounding statics and splicing the child's dynamics into the parent's,
  exactly like upstream's `Phoenix.LiveView.Diff` component traversal.
  Leaves (`binary`, `Phoenix.LiveView.Component`, comprehension lists)
  stay as their own dynamic slots.
  """
  def expand(%__MODULE__{static: [first | static_rest], dynamic: dynamic})
      when is_list(dynamic) do
    {dyn_rev, static_rev, current} =
      Enum.reduce(Enum.zip(static_rest, dynamic), {[], [], first}, fn {static, value}, acc ->
        merge_value(value, static, acc)
      end)

    %__MODULE__{static: Enum.reverse([current | static_rev]), dynamic: Enum.reverse(dyn_rev)}
  end

  def expand(%__MODULE__{} = rendered), do: rendered

  defp merge_value(
         %__MODULE__{static: [cfirst | ctail], dynamic: cd},
         tail_static,
         {dyn_rev, static_rev, current}
       ) do
    {dyn2, static2, current2} =
      Enum.reduce(Enum.zip(ctail, cd), {dyn_rev, static_rev, current <> cfirst}, fn
        {cstatic, cvalue}, acc -> merge_value(cvalue, cstatic, acc)
      end)

    {dyn2, static2, current2 <> tail_static}
  end

  defp merge_value(value, static, {dyn_rev, static_rev, current}) do
    {[value | dyn_rev], [current | static_rev], static}
  end

  def to_iodata(%__MODULE__{} = rendered) do
    {wire, _pool} = to_wire(rendered, Phoenix.LiveView.ComponentPool.new())
    wire_to_iodata(wire)
  end

  defp wire_to_iodata(%{"s" => [first | static_rest]} = wire) do
    [first | interleave_wire(wire, static_rest, Map.get(wire, "c", %{}), 0)]
  end

  defp interleave_wire(wire, [static | static_rest], c, index) do
    marker = Integer.to_string(index)

    [wire_value_to_iodata(Map.get(wire, marker), c), static | interleave_wire(wire, static_rest, c, index + 1)]
  end

  defp interleave_wire(_wire, [], _c, _index), do: []

  defp wire_value_to_iodata(cid, c) when is_integer(cid) do
    case Map.fetch(c, Integer.to_string(cid)) do
      {:ok, subtree} -> wire_to_iodata(subtree)
      :error -> []
    end
  end

  defp wire_value_to_iodata(value, _c) when is_binary(value), do: value
  defp wire_value_to_iodata(nil, _c), do: []

  # List values (comprehensions with component slots) interleave literal
  # strings and integer cids; resolve each element like a tree slot.
  defp wire_value_to_iodata(list, c) when is_list(list) do
    Enum.map(list, &wire_value_to_iodata(&1, c))
  end

  # Comprehension output may embed Rendered trees produced by function
  # components; flatten them to HTML. A component in a list raises with a
  # clear message (live_component inside for-comprehensions is not
  # supported yet, see the Safe impl of Phoenix.LiveView.Component).
  defp flatten_value(%__MODULE__{} = rendered) do
    {wire, _pool} = to_wire(rendered, Phoenix.LiveView.ComponentPool.new())
    wire_to_iodata(wire)
  end

  defp flatten_value(%Phoenix.LiveView.Component{component: module, id: id}) do
    raise ArgumentError,
          "cannot convert component #{inspect(module)} with id #{inspect(id)} to HTML; " <>
            "components inside for comprehensions are not supported yet"
  end

  defp flatten_value(value) when is_list(value), do: Enum.map(value, &flatten_value/1)
  defp flatten_value(value), do: value

  @doc """
  Converts the tree to the wire format: statics under `"s"` and dynamic
  values by decimal key. `Phoenix.LiveView.Component` slots hold the
  integer cid, with the component's own subtree under `"c"` (upstream's
  `@components` pool). Pass a `Phoenix.LiveView.ComponentPool` to keep cid
  assignments and component state across renders; returns the updated pool.
  """
  def to_wire(%__MODULE__{} = rendered) do
    {wire, _pool} = to_wire(rendered, Phoenix.LiveView.ComponentPool.new())
    wire
  end

  def to_wire(%__MODULE__{} = rendered, %Phoenix.LiveView.ComponentPool{} = pool) do
    wire_tree(expand(rendered), pool)
  end

  defp wire_tree(%__MODULE__{static: static, dynamic: dynamic}, pool) do
    {values, cmap, pool} = render_dynamic(dynamic, pool)
    wire = wire_map(static, values)
    wire = if cmap == %{}, do: wire, else: Map.put(wire, "c", cmap)
    {wire, pool}
  end

  defp render_dynamic(dynamic, pool) do
    Enum.reduce(dynamic, {[], %{}, pool}, fn
      %Phoenix.LiveView.Component{} = component, {values, cmap, pool} ->
        {child_wire, cid, pool} =
          Phoenix.LiveView.ComponentPool.render_component(component, pool)

        {values ++ [cid], Map.put(cmap, Integer.to_string(cid), child_wire), pool}

      value, {values, cmap, pool} when is_list(value) ->
        {parts, cmap, pool} = render_list(value, cmap, pool, [])
        {values ++ [parts], cmap, pool}

      value, {values, cmap, pool} ->
        {values ++ [IO.iodata_to_binary(flatten_value(value))], cmap, pool}
    end)
  end

  # A comprehension that emits live_components stays a list on the wire:
  # literal parts (contiguous strings joined) interleaved with integer
  # cids, each component's subtree under this tree's "c" pool — matching
  # upstream's list traversal putting cids inline in list values.
  defp render_list([], cmap, pool, parts), do: {join_parts(parts), cmap, pool}

  defp render_list([%Phoenix.LiveView.Component{} = component | rest], cmap, pool, parts) do
    {child_wire, cid, pool} =
      Phoenix.LiveView.ComponentPool.render_component(component, pool)

    render_list(rest, Map.put(cmap, Integer.to_string(cid), child_wire), pool, parts ++ [cid])
  end

  defp render_list([value | rest], cmap, pool, parts) when is_list(value) do
    {inner, cmap, pool} = render_list(value, cmap, pool, [])
    render_list(rest, cmap, pool, parts ++ inner)
  end

  defp render_list([value | rest], cmap, pool, parts) do
    render_list(rest, cmap, pool, parts ++ [IO.iodata_to_binary(flatten_value(value))])
  end

  defp join_parts(parts), do: join_parts(Enum.reverse(parts), [])
  defp join_parts([], acc), do: acc

  defp join_parts([first, second | rest], acc) when is_binary(first) and is_binary(second),
    do: join_parts([second <> first | rest], acc)

  defp join_parts([part | rest], acc), do: join_parts(rest, [part | acc])

  defp wire_map(static, dynamic) do
    indexed =
      Enum.reduce(dynamic, {0, []}, fn value, {i, acc} ->
        {i + 1, [{Integer.to_string(i), value} | acc]}
      end)
      |> elem(1)
      |> Enum.reverse()

    Map.merge(%{"s" => static}, Map.new(indexed))
  end
end
