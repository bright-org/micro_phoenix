defmodule Phoenix.Socket do
  @moduledoc false
  defstruct assigns: %{},
            transport_pid: nil,
            pubsub_server: nil,
            topic: nil,
            join_ref: nil,
            opts: []

  defmacro __using__(_opts) do
    quote do
      import Phoenix.Socket, only: [channel: 2]
      Module.register_attribute(__MODULE__, :phoenix_channels, accumulate: true)
      @before_compile Phoenix.Socket
    end
  end

  defmacro channel(topic, module) do
    quote do
      @phoenix_channels {unquote(topic), unquote(module)}
    end
  end

  defmacro __before_compile__(env) do
    channels = env.module |> Module.get_attribute(:phoenix_channels) |> Enum.reverse()

    quote do
      def __channel_for__(topic),
        do: Phoenix.Socket.find_channel(topic, unquote(Macro.escape(channels)))
    end
  end

  def find_channel(_topic, []), do: nil

  def find_channel(topic, [{pattern, module} | remaining]) do
    size = byte_size(pattern)

    if size > 0 and binary_part(pattern, size - 1, 1) == "*" do
      prefix = binary_part(pattern, 0, size - 1)

      if Phoenix.Binary.starts_with?(topic, prefix),
        do: module,
        else: find_channel(topic, remaining)
    else
      if topic == pattern, do: module, else: find_channel(topic, remaining)
    end
  end

  def assign(%__MODULE__{} = socket, key, value) do
    %{socket | assigns: Map.put(socket.assigns, key, value)}
  end
end
