defmodule Phoenix.LiveView.Rendered do
  @moduledoc """
  Static/dynamic split template result, mirroring upstream
  `Phoenix.LiveView.Rendered` in shape (no fingerprint, no per-key diff yet).

  `static` holds `length(dynamic) + 1` literal HTML chunks. `dynamic` holds
  the runtime-rendered values (iodata) for each interpolation site, in
  document order.

  `to_iodata/1` wraps each dynamic value in `<!--i-->` / `<!--/i-->` comment
  holes, matching the anchors upstream's `Phoenix.LiveView.Diff` embeds in
  rendered HTML, so clients can patch a dynamic region in place.

  `to_wire/1` emits the upstream client wire form: a map with `"s"` for the
  static list and decimal-string keys `"0".."n-1"` for each dynamic value.
  Later diffs are partial maps of the same shape that the client merges.
  """

  defstruct [:static, :dynamic]

  def to_iodata(%__MODULE__{static: [first | static_rest], dynamic: dynamic}) do
    [first | interleave(static_rest, dynamic, 0)]
  end

  defp interleave([static | statics], [dynamic | dynamics], index) do
    marker = Integer.to_string(index)

    [
      "<!--",
      marker,
      "-->",
      dynamic,
      "<!--/",
      marker,
      "-->",
      static
      | interleave(statics, dynamics, index + 1)
    ]
  end

  defp interleave([], [], _index), do: []

  def to_wire(%__MODULE__{static: static, dynamic: dynamic}) do
    dynamics = Enum.map(dynamic, &IO.iodata_to_binary/1)
    indexed =
      dynamics
      |> Enum.reduce({0, []}, fn value, {i, acc} ->
        {i + 1, [{Integer.to_string(i), value} | acc]}
      end)
      |> elem(1)
    Map.merge(%{"s" => static}, Map.new(indexed))
  end
end
