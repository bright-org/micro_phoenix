defmodule Phoenix.LiveView.SessionStore do
  @moduledoc """
  Server-side store that keeps a LiveView's assigns under the join session
  token, so state survives a client reconnect (the WS connection process dies
  on disconnect).

  This is not upstream's signed session cookie: upstream restores through
  `mount/3` receiving the signed session, while we merge stored assigns back
  onto the freshly mounted socket. The user-visible behaviour (state survives
  reconnects and reloads within the same browser tab) is the goal; the
  mechanism differs and is noted on purpose.

  Entries expire after `@ttl_ms` without an update.
  """

  use GenServer

  @ttl_ms 1_800_000

  def ensure_started do
    case Process.whereis(__MODULE__) do
      nil ->
        case GenServer.start_link(__MODULE__, [], name: __MODULE__) do
          {:ok, pid} -> pid
          {:error, {:already_started, pid}} -> pid
        end

      pid ->
        pid
    end
  end

  def put(token, assigns) when is_binary(token) do
    GenServer.call(ensure_started(), {:put, token, assigns})
  end

  def fetch(token) when is_binary(token) do
    GenServer.call(ensure_started(), {:fetch, token})
  end

  @impl true
  def init(_), do: {:ok, %{}}

  @impl true
  def handle_call({:put, token, assigns}, _from, state) do
    now = :erlang.system_time(:millisecond)
    {:reply, :ok, Map.put(state, token, {now, assigns})}
  end

  def handle_call({:fetch, token}, _from, state) do
    now = :erlang.system_time(:millisecond)

    case Map.get(state, token) do
      nil ->
        {:reply, :miss, state}

      {ts, assigns} when now - ts > @ttl_ms ->
        {:reply, :miss, Map.delete(state, token)}

      {_ts, assigns} ->
        {:reply, {:ok, assigns}, state}
    end
  end
end
