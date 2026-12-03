defmodule Phoenix.LiveView.Component do
  @moduledoc """
  Marker struct for a stateful `live_component`, mirroring the upstream
  `Phoenix.LiveView.Component` shape (`:id`, `:component`, `:assigns`).

  It is never rendered to HTML directly: `Phoenix.LiveView.Rendered.to_wire/2`
  replaces it with a numeric component id (cid) and puts the component's
  subtree into the wire's `"c"` pool, like upstream's `Phoenix.LiveView.Diff`.
  """

  defstruct [:id, :component, :assigns]

  defimpl Phoenix.HTML.Safe do
    def to_iodata(%{id: id, component: component}) do
      raise ArgumentError,
            "cannot convert component #{inspect(component)} with id #{inspect(id)} to HTML; " <>
              "components inside for comprehensions are not supported yet"
    end
  end
end

defmodule Phoenix.LiveComponent.CID do
  @moduledoc """
  The value of `@myself` inside a `live_component`. It renders as the numeric
  component id, so `phx-target={@myself}` carries the cid to the server.
  """

  defstruct [:cid]

  defimpl Phoenix.HTML.Safe do
    def to_iodata(%{cid: cid}), do: Integer.to_string(cid)
  end

  defimpl String.Chars do
    def to_string(%{cid: cid}), do: Integer.to_string(cid)
  end
end

defmodule Phoenix.LiveComponent do
  @moduledoc """
  Stateful components rendered by a LiveView.

  A component module defines `render/1` and may define `mount/1`,
  `update/2` and `handle_event/3` with the same socket contract as a
  LiveView. Its template uses `<.live_component module={Mod} id="stable-id" ...>`;
  events inside it route back to the component when they carry
  `phx-target={@myself}`.
  """

  defmacro __using__(_opts) do
    quote do
      use Phoenix.Component
      @__phoenix_live_view__ true
    end
  end
end
