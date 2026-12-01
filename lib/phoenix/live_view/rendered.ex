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
    %{
      "static" => static,
      "dynamic" => Enum.map(dynamic, &IO.iodata_to_binary/1)
    }
  end
end
