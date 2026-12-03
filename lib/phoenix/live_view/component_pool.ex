defmodule Phoenix.LiveView.ComponentPool do
  @moduledoc """
  Per-connection state for stateful `live_component`s, mirroring the
  `{cid_to_component, id_to_cid, uuids}` triple of upstream's
  `Phoenix.LiveView.Diff`.

  `render_component/2` assigns a cid to a `{module, id}` pair (reusing the
  previous cid for a stable id), runs the `mount/1` + `update/2` contract,
  and returns the component's wire subtree. The updated pool is threaded
  through every render of the connection.
  """

  defstruct id_to_cid: %{}, cid_to_socket: %{}, next_cid: 1

  def new, do: %__MODULE__{}

  def render_component(
        %Phoenix.LiveView.Component{id: id, component: module, assigns: attrs},
        %__MODULE__{} = pool
      ) do
    key = {module, to_string(id)}

    case Map.fetch(pool.id_to_cid, key) do
      {:ok, cid} ->
        socket = apply_update(module, attrs, Map.get(pool.cid_to_socket, cid), cid)
        render_slot(module, socket, cid, put_socket(pool, cid, socket))

      :error ->
        cid = pool.next_cid
        socket = mount_and_update(module, attrs, cid)
        render_slot(module, socket, cid, put_cid(pool, cid, key, socket))
    end
  end

  defp render_slot(module, socket, cid, pool) do
    rendered = module.render(socket)
    {wire, pool} = Phoenix.LiveView.Rendered.to_wire(rendered, pool)
    {wire, cid, pool}
  end

  defp mount_and_update(module, attrs, cid) do
    attrs = with_myself(attrs, attrs, cid)
    socket = %Phoenix.LiveView.Socket{view: module, assigns: attrs}

    socket =
      if function_exported?(module, :mount, 1) do
        case module.mount(socket) do
          {:ok, socket} -> socket
          {:ok, socket, _} -> socket
        end
      else
        socket
      end

    apply_update(module, attrs, socket, cid)
  end

  defp apply_update(module, attrs, socket, cid) do
    base = socket || %Phoenix.LiveView.Socket{view: module, assigns: %{}}
    attrs = with_myself(base.assigns, attrs, cid)

    if function_exported?(module, :update, 2) do
      case module.update(attrs, base) do
        {:ok, socket} -> socket
        {:ok, socket, _} -> socket
      end
    else
      %{base | assigns: Map.merge(base.assigns, attrs)}
    end
  end

  # `@myself` keeps the cid of the first mount so phx-target stays stable
  # across re-renders, like upstream passing `myself` only when new.
  defp with_myself(base, attrs, cid) do
    myself =
      case Map.fetch(base, :myself) do
        {:ok, existing} -> existing
        :error -> %Phoenix.LiveComponent.CID{cid: cid}
      end

    Map.put(attrs, :myself, myself)
  end

  defp put_socket(pool, cid, socket) do
    %{pool | cid_to_socket: Map.put(pool.cid_to_socket, cid, socket)}
  end

  defp put_cid(pool, cid, key, socket) do
    %{
      pool
      | id_to_cid: Map.put(pool.id_to_cid, key, cid),
        next_cid: pool.next_cid + 1
    }
    |> put_socket(cid, socket)
  end

  @doc """
  Dispatches an event carrying `phx-target` to the component's
  `handle_event/3`. Returns `{:component, updated_pool}` when handled and
  `:view` when the event should fall back to the parent LiveView.
  """
  def handle_event(%__MODULE__{} = pool, cid, event, value) do
    case Map.fetch(pool.cid_to_socket, cid) do
      {:ok, socket} ->
        module = socket.view

        if function_exported?(module, :handle_event, 3) do
          socket =
            case module.handle_event(event, value, socket) do
              {:noreply, socket} -> socket
              {:noreply, socket, _} -> socket
              {:reply, _reply, socket} -> socket
              {:reply, _reply, socket, _} -> socket
            end

          {:component, put_socket(pool, cid, socket)}
        else
          :view
        end

      :error ->
        :view
    end
  end

  def handle_event(nil, _cid, _event, _value), do: :view
end
