# MicroPhoenix

A minimal Elixir implementation of Phoenix that runs on
[AtomVM](https://github.com/atomvm/AtomVM). It is built on a `:socket`-based
HTTP server with no external dependencies, and serves static HTML plus REST
APIs.

LiveView support is split out into a separate package,
[`micro_phoenix_live_view`](https://github.com/bright-org/micro_phoenix_live_view).

Routing is supplied by the application that depends on this library.

## Layout

```
lib/
  micro_phoenix.ex              # Entry point; starts the HTTP server
  micro_phoenix/
    application.ex               # Supervisor startup
    registry.ex                  # Router registration
    request.ex                   # HTTP request parser
    response.ex                  # HTTP response builder
    static.ex                    # Static file responses
  phoenix/                       # Phoenix-compatible layer
    endpoint.ex                  # Phoenix.Endpoint
    router.ex                    # Phoenix.Router
    controller.ex                # Phoenix.Controller
    template.ex                  # HEEx template rendering
    socket.ex                    # Phoenix.Socket
    ...
priv/
  www/
    index.html                   # Example page for the consuming app
mix.exs
```

## Setup

### 1. Install AtomVM (build from source)

```bash
git clone https://github.com/atomvm/AtomVM.git
cd AtomVM && mkdir build && cd build
cmake .. && make -j4
sudo make install
```

Check:

```bash
atomvm -v
```

### 2. Fetch dependencies

```bash
mix deps.get
```

### 3. Run AtomVM compatibility checks

```bash
mix atomvm.check
```

Older AtomVM builds may flag `Supervisor.start_link/2` in `mix atomvm.check`,
but `micro_phoenix` relies on a Supervisor-based setup.

### 4. Build the AVM

```bash
mix atomvm.packbeam
```

This produces `micro_phoenix.avm`.

### 5. Register a router in the consuming app

`micro_phoenix` has no routing of its own for HTML or API requests — the
consuming app registers its router at startup. `micro_phoenix` runs as a
dependency, and `MicroPhoenix.Application` adds the HTTP server to the
supervision tree via `children = [MicroPhoenix]`.

`MicroPhoenix.Registry.register_router/1` stores a function, and the HTTP
server calls it for each incoming request.

### 6. Run on AtomVM

Pass the standard library AVM, `atomvmlib.avm`, alongside the app:

```bash
atomvm /tmp/AtomVM/build/libs/atomvmlib.avm micro_phoenix.avm
```

Then open `http://localhost:8080/`.

## Development checks

Compile with the host Elixir:

```bash
mix compile
```

Check AtomVM build output:

```bash
mix atomvm.check
mix atomvm.packbeam
ls -l *.avm
```

## Using it as a library

`micro_phoenix` is used as an HTTP server library; the consuming app defines
its own router.

```elixir
defmodule MyApp.Router do
  alias MicroPhoenix.Request

  def route(%Request{method: :get, path: "/"}) do
    {:ok, 200, "text/html", :atomvm.read_priv(:my_app, "www/index.html")}
  end

  def route(%Request{method: :get, path: "/api/status"}) do
    {:ok, 200, "application/json", ~s({"status":"ok","vm":"AtomVM","version":"0.1.0"})}
  end

  def route(%Request{}) do
    {:error, 404}
  end
end
```

The app registers its router function at startup with
`MicroPhoenix.Registry.register_router/1`:

```elixir
MicroPhoenix.Registry.register_router(&MyApp.Router.route/1)
```

To serve `priv/www/index.html` on AtomVM, use `:atomvm.read_priv/2` instead
of `File.read!/1`, which AtomVM does not implement.

A typical `Application.start/2` in a consuming app looks like this:

```elixir
defmodule MicroScaffoldExample.Application do
  use Application

  @impl true
  def start(_type, _args) do
    MicroPhoenix.Registry.register_router(&MicroScaffoldExampleWeb.Router.route/1)

    children = [
      MicroScaffoldExample.Repo
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: MicroScaffoldExample.Supervisor)
  end
end
```

See [`micro_scaffold_example`](https://github.com/bright-org/micro_scaffold_example)
for a complete sample app.

## See also

- [AtomVM](https://github.com/atomvm/AtomVM)
- [ExAtomVM](https://github.com/atomvm/ExAtomVM)
- [micro_phoenix_live_view](https://github.com/bright-org/micro_phoenix_live_view)
