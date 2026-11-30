defmodule Phoenix.LiveView.Rendered do
  @moduledoc """
  Static/dynamic split template result, mirroring upstream
  `Phoenix.LiveView.Rendered` in shape (no fingerprint, no per-key diff yet).

  `static` holds `length(dynamic) + 1` literal HTML chunks. `dynamic` holds
  the runtime-rendered values (iodata) for each interpolation site, in
  document order.
  """

  defstruct [:static, :dynamic]

  def to_iodata(%__MODULE__{static: [first | static_rest], dynamic: dynamic}) do
    [first | interleave(static_rest, dynamic)]
  end

  defp interleave([static | statics], [dynamic | dynamics]) do
    [dynamic, static | interleave(statics, dynamics)]
  end

  defp interleave([], []), do: []

  def to_wire(%__MODULE__{static: static, dynamic: dynamic}) do
    %{
      "static" => static,
      "dynamic" => Enum.map(dynamic, &IO.iodata_to_binary/1)
    }
  end
end
