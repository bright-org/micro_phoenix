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

  # Keyed comprehension slot: shared element statics under "s" and
  # positional element dynamics under "k" ("kc" = element count).
  defp wire_value_to_iodata(%{"k" => keyed} = slot, c) do
    statics = Map.get(slot, "s", [])
    expand_elements(keyed, statics, c, 0, Map.get(keyed, "kc", 0))
  end

  defp expand_elements(_keyed, _statics, _c, index, count) when index >= count, do: []

  defp expand_elements(keyed, statics, c, index, count) do
    element = Map.get(keyed, Integer.to_string(index), %{})
    [expand_element(statics, element, c) | expand_elements(keyed, statics, c, index + 1, count)]
  end

  defp expand_element([], _element, _c), do: []
  defp expand_element([first | rest], element, c), do: [first | expand_slots(rest, element, c, 0)]

  defp expand_slots([static | rest], element, c, index) do
    marker = Integer.to_string(index)
    [wire_value_to_iodata(Map.get(element, marker), c), static | expand_slots(rest, element, c, index + 1)]
  end

  defp expand_slots([], _element, _c, _index), do: []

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
        {slot, cmap, pool} = render_comprehension(value, cmap, pool)
        {values ++ [slot], cmap, pool}

      value, {values, cmap, pool} ->
        {values ++ [IO.iodata_to_binary(flatten_value(value))], cmap, pool}
    end)
  end

  # Comprehensions (a for evaluates each iteration to its body template) take
  # the upstream keyed wire shape: the slot value is
  # `%{"s" => element statics, "k" => %{"kc" => count, "i" => element}}`,
  # where every element carries only its dynamic values (upstream `@static`
  # plus `@keyed`/`@keyed_count`, diff.ex:56). Element templates are
  # identical per for, so their shared statics are recovered by differencing
  # normalized element tokens against the first element: a position holding a
  # cid or differing anywhere is a dynamic, the rest is statics. A binary
  # identical in every element is treated as statics, which is
  # display-identical; cids are unique so component slots always differ.
  # When element shapes disagree or nothing is dynamic the slot falls back to
  # the flat literal/cid list (the pre-keyed shape) and diffs resend it
  # whole.
  defp render_comprehension([], cmap, pool), do: {[], cmap, pool}

  defp render_comprehension(elements, cmap, pool) do
    # EEx accumulates each element's iodata in reverse; normalize to source
    # order so statics runs and dynamic slots follow document order.
    {tokens, cmap, pool} = normalize_all(elements, [], cmap, pool)
    base = hd(tokens)

    if same_lengths?(tokens, length(base)) do
      dynamic_positions = dynamic_positions(base, tokens, 0, [])

      if dynamic_positions == [] do
        {flatten_tokens(tokens), cmap, pool}
      else
        {keyed, _} =
          Enum.reduce(tokens, {%{"kc" => length(tokens)}, 0}, fn element, {acc, pos} ->
            {Map.put(
               acc,
               Integer.to_string(pos),
               element_map(element, dynamic_positions, 0, 0, %{})
             ), pos + 1}
          end)

        {%{"s" => element_statics(base, dynamic_positions, 0, [], ""), "k" => keyed}, cmap, pool}
      end
    else
      {flatten_tokens(tokens), cmap, pool}
    end
  end

  defp normalize_all([element | rest], acc, cmap, pool) do
    {toks, cmap, pool} = normalize_element(element, [], cmap, pool)
    normalize_all(rest, [Enum.reverse(toks) | acc], cmap, pool)
  end

  defp normalize_all([], acc, cmap, pool), do: {Enum.reverse(acc), cmap, pool}

  defp same_lengths?([tokens | rest], len) do
    length(tokens) == len and same_lengths?(rest, len)
  end

  defp same_lengths?([], _len), do: true

  defp dynamic_positions([], _all, _position, acc), do: acc

  defp dynamic_positions([token | rest], all, position, acc) do
    dynamic =
      not is_binary(token) or
        token_differs?(all, position, token)

    if dynamic do
      dynamic_positions(rest, all, position + 1, acc ++ [position])
    else
      dynamic_positions(rest, all, position + 1, acc)
    end
  end

  defp token_differs?([], _position, _token), do: false

  defp token_differs?([tokens | rest], position, token) do
    nth_token(tokens, position) != token or token_differs?(rest, position, token)
  end

  defp nth_token([token | _], 0), do: token
  defp nth_token([_ | rest], position), do: nth_token(rest, position - 1)

  # Statics are the base element's contiguous binary runs between dynamic
  # slots, including the (possibly empty) leading and trailing runs.
  defp element_statics([], _positions, _position, reversed, current) do
    Enum.reverse([current | reversed])
  end

  defp element_statics([token | rest], positions, position, reversed, current) do
    if position in positions do
      element_statics(rest, positions, position + 1, [current | reversed], "")
    else
      element_statics(rest, positions, position + 1, reversed, current <> token)
    end
  end

  defp element_map([], _positions, _position, _slot, emap), do: emap

  defp element_map([token | rest], positions, position, slot, emap) do
    if position in positions do
      element_map(rest, positions, position + 1, slot + 1,
        Map.put(emap, Integer.to_string(slot), token))
    else
      element_map(rest, positions, position + 1, slot, emap)
    end
  end

  defp normalize_element(element, acc, cmap, pool)

  defp normalize_element([], acc, cmap, pool), do: {Enum.reverse(acc), cmap, pool}

  defp normalize_element(%Phoenix.LiveView.Component{} = component, acc, cmap, pool) do
    {child_wire, cid, pool} =
      Phoenix.LiveView.ComponentPool.render_component(component, pool)

    normalize_element([], acc ++ [cid], Map.put(cmap, Integer.to_string(cid), child_wire), pool)
  end

  defp normalize_element([%Phoenix.LiveView.Component{} = component | rest], acc, cmap, pool) do
    {child_wire, cid, pool} =
      Phoenix.LiveView.ComponentPool.render_component(component, pool)

    normalize_element(rest, acc ++ [cid], Map.put(cmap, Integer.to_string(cid), child_wire), pool)
  end

  defp normalize_element([value | rest], acc, cmap, pool) when is_list(value) do
    {inner, cmap, pool} = normalize_element(value, [], cmap, pool)
    normalize_element(rest, acc ++ inner, cmap, pool)
  end

  defp normalize_element([value | rest], acc, cmap, pool) do
    normalize_element(
      rest,
      acc ++ [IO.iodata_to_binary(flatten_value(value))],
      cmap,
      pool
    )
  end

  defp normalize_element(value, acc, cmap, pool) do
    normalize_element([], acc ++ [IO.iodata_to_binary(flatten_value(value))], cmap, pool)
  end

  defp flatten_tokens(tokens), do: join_adjacent(flatten_all(tokens, []))

  defp flatten_all([], acc), do: acc
  defp flatten_all([[] | rest], acc), do: flatten_all(rest, acc)

  defp flatten_all([[head | tail] | rest], acc) do
    flatten_all([head | tail ++ rest], acc)
  end

  defp flatten_all([token | rest], acc), do: flatten_all(rest, acc ++ [token])

  # Merge adjacent binary tokens so the flat list keeps the
  # statics/cid alternation the client expects.
  defp join_adjacent(tokens), do: join_adjacent(tokens, [])
  defp join_adjacent([first, second | rest], acc) when is_binary(first) and is_binary(second),\
    do: join_adjacent([second <> first | rest], acc)

  defp join_adjacent([part | rest], acc), do: join_adjacent(rest, [part | acc])
  defp join_adjacent([], acc), do: Enum.reverse(acc)

  defp wire_map(static, dynamic) do
    indexed =
      Enum.reduce(dynamic, {0, []}, fn value, {i, acc} ->
        {i + 1, [{Integer.to_string(i), value} | acc]}
      end)
      |> elem(1)
      |> Enum.reverse()

    Map.merge(%{"s" => static}, Map.new(indexed))
  end

  @doc """
  Shares identical statics across a full-render wire or diff: every `"s"`
  (root and `"c"` subtrees, recursively) is replaced by an integer position
  and the statics themselves are sent once under a root `"p"` pool, mirroring
  upstream's `maybe_share_template`/`@template`. The key is the statics value
  itself (upstream fingerprints come from compile time; the wire shape is the
  same). Only applied to the sent copy — stored trees keep full statics so
  diffs can compare them. Diffs without any `"s"` are returned unchanged.
  """
  def share_statics(wire) do
    {shared, _to_pos, pool} = share_tree(wire, %{}, %{})

    if map_size(pool) > 0 do
      Map.put(shared, "p", pool)
    else
      shared
    end
  end

  defp share_tree(%{} = node, to_pos, pool) do
    case Map.fetch(node, "s") do
      {:ok, statics} when is_list(statics) ->
        {pos, to_pos, pool} = put_statics(statics, to_pos, pool)
        share_children(Map.put(node, "s", pos), to_pos, pool)

      _ ->
        share_children(node, to_pos, pool)
    end
  end

  # Every nested map is walked for `"s"`: the `"c"` component pool, but also
  # comprehension slot values (keyed shape, `"s"` = element statics shared
  # across all elements). Element maps carry only dynamic values and pass
  # through unchanged.
  defp share_children(node, to_pos, pool) do
    {shared, to_pos, pool} =
      Enum.reduce(node, {%{}, to_pos, pool}, fn
        {key, value}, {acc, tp, pl} when is_map(value) ->
          {value, tp, pl} = share_tree(value, tp, pl)
          {Map.put(acc, key, value), tp, pl}

        {key, value}, {acc, tp, pl} ->
          {Map.put(acc, key, value), tp, pl}
      end)

    {shared, to_pos, pool}
  end

  defp put_statics(statics, to_pos, pool) do
    case Map.fetch(to_pos, statics) do
      {:ok, pos} ->
        {pos, to_pos, pool}

      :error ->
        pos = map_size(pool)
        {pos, Map.put(to_pos, statics, pos), Map.put(pool, pos, statics)}
    end
  end
end
