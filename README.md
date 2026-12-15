# MicroPhoenix

**Phoenix, for AtomVM.** MicroPhoenix is the web layer of an AtomVM-flavored
Phoenix stack: think of it as an *AtomVM edition fork* of Phoenix and Phoenix
LiveView. It lets ordinary Phoenix/LiveView application code run on
[AtomVM](https://github.com/atomvm/AtomVM) — an Erlang VM for constrained
environments — without changing the application code.

One honest caveat about the word "fork":

- `phoenix` and `phoenix_live_view` here are **not git forks** — no upstream
  source code is copied. They are minimal reimplementations that deliberately
  keep the upstream surface: module names, macros, configuration keys, HTML
  markup (`phx-*` attributes), and the LiveView wire protocol.
- Parts of the ecosystem *are* real forks, kept under
  [bright-org](https://github.com/bright-org) with their upstream app names
  unchanged (`phoenix_html` → `micro_phoenix_html`, `gettext`, `ecto`,
  `ecto_sql`, `postgrex`, `db_connection`).
- Anything AtomVM cannot do (file watchers, npm toolchains, pieces of the
  Elixir standard library and OTP) is covered by minimal or no-op stand-ins
  **inside this library**, so your app's `mix.exs` and config stay as close to
  stock Phoenix as possible.

## The repository family

| Repo | OTP app | Role |
|---|---|---|
| `micro_phoenix` (this repo) | `:micro_phoenix` | Phoenix subset (Endpoint, Router, Controller, Template/HEEx, Socket/Channel, statics, verified routes, ConnTest, AtomVM packaging) plus `MicroPhoenix`, a `:socket`-based HTTP server that serves the app on AtomVM itself |
| [`micro_phoenix_live_view`](https://github.com/bright-org/micro_phoenix_live_view) | `:micro_phoenix_live_view` | Phoenix LiveView subset (LiveView, LiveComponent, JS, diff protocol, bundled `lv.js` client) |
| `phoenix_micro_example` | `:phoenix_micro_example` | Sample `mix phx.new`-style CRUD blog app. The same code runs on real Phoenix and on this stack |

Dependencies are wired through a `fork_dep/3` helper in the sample's
`mix.exs`: a local path when an env var is set, otherwise the bright-org
GitHub fork. A stock app adds one line per dependency:

```elixir
fork_dep(:micro_phoenix, "MICRO_PHOENIX_PATH", "bright-org/micro_phoenix", "main"),
fork_dep(:micro_phoenix_live_view, "MICRO_PHOENIX_LV_PATH", "bright-org/micro_phoenix_live_view", "main"),
```

## What is implemented

- `Phoenix.Endpoint` with a `GenTCPAdapter` and supervision tree — a real
  HTTP + WebSocket server on AtomVM (`Phoenix.Endpoint.Server`,
  `Phoenix.Endpoint.Supervisor`).
- `Phoenix.Router` (`get`/`post`/`live`, scopes, plugs), `Phoenix.Controller`
  (formats, params, flash), plug-style pipelines.
- `Phoenix.Template`: HEEx (`sigil_H`) compiled to `Phoenix.LiveView.Rendered`
  trees, root/app layouts via the `:layout` assigns (the `use Phoenix.Controller,
  layouts: [...]` shape used by generated apps).
- `Phoenix.VerifiedRoutes` — the `~p` sigil.
- `Phoenix.Socket` + `Phoenix.Channel` behaviour over a hand-written WebSocket
  implementation (`Phoenix.WebSocket`, `Phoenix.WebSocket.SHA1`).
- `Phoenix.PubSub` — single-node, in-process (a registered process, not the
  distributed upstream).
- LiveView support lives in `micro_phoenix_live_view` (HTTP first render,
  WebSocket join, events, diff-only patching, LiveComponents incl. nesting,
  shared statics, `patch` link navigation, form input handling).
- `Phoenix.MicroBridge` — an addition that does **not** exist upstream: it
  adapts `MicroPhoenix`'s raw HTTP requests to `Phoenix.Router.call/2` for the
  AtomVM serving path.
- Mix tasks: `mix phoenix.atomvm.packbeam`, `mix phoenix.atomvm.run`,
  `mix phoenix.atomvm.compat_beams`.
- A compatibility layer of small stand-ins for Elixir/OTP pieces AtomVM lacks
  (`String`, `Path`, `Code`, `Calendar`/`DateTime` helpers, `telemetry`…) —
  see `lib/phoenix/stubs.ex` and `lib/atom_vm/`.

## What is not implemented (yet)

- **Server-initiated push.** `push_patch/2`, `push_navigate/2`, `push_event/3`
  and `Phoenix.LiveView.send_update`-driven pushes are absent. Client-initiated
  navigation (`patch` links → `live_patch` events) and all `phx-*` events work.
- **Streams.** `Phoenix.LiveView.LiveStream` is a struct placeholder;
  `stream_configure` / `stream_insert` are not implemented.
- **Fingerprint/statics caching across sessions** (statics are shared per
  session only).
- **Dev tools are no-ops by design.** `Phoenix.LiveReloader`,
  `Phoenix.LiveReloader.Socket`, `Phoenix.Ecto.CheckRepoStatus`,
  `Phoenix.LiveDashboard.*` exist as inert modules (`lib/phoenix/stubs.ex`).
  Upstream ships those as the separate `phoenix_live_reload` / `phoenix_ecto`
  packages; AtomVM has no file watcher, and `file_system` cannot even build on
  recent macOS SDKs, so we provide the same names as no-ops instead of extra
  dependencies. Real hot reload is unavailable.
- `Phoenix.Template.render_to_string/4` is not implemented, and the sample's
  `ErrorJSON` `404.json` / `500.json` bodies differ from stock Phoenix
  fixtures (these are the known sample test failures).
- **No esbuild/tailwind at runtime.** Static assets are prebuilt; the LiveView
  client JS is compiled into `micro_phoenix_live_view` and served at
  `/assets/lv.js` by `Phoenix.LiveView.Assets` (no node/npm on the device).

## How the compatibility claims are checked

All of this was measured, not asserted:

- **Same app code, both stacks.** The sample's `lib/` + `config/` compiled
  unmodified against real `phoenix 1.7.26` + `phoenix_live_view 1.0.9`
  (`mix compile`, exit 0), and its CRUD actually ran there: voting over real
  WebSockets, parent + nested `LiveComponent`s, and a form `create` persisted
  to Postgres.
- **Naming.** Of the 18 public modules in `micro_phoenix_live_view`, 13 share
  their exact upstream names; the file layout mirrors upstream
  `lib/phoenix_live_view/`. The five that differ are our internals
  (`Assets`, `Compiler`, `ComponentPool`, `RenderedEngine`, `SessionStore`).
- **Wire & markup.** Upstream-shaped Phoenix.Socket traffic (`join` on `lv:`
  topics, `event`, `live_patch`, `heartbeat`, diff replies) and stock
  `phx-click` / `phx-target` / `data-phx-*` markup.

Scope of the claim: the **app-facing surface** (APIs, names, markup, wire).
Internal implementations are ours and differ from upstream by design.

## Running the sample on AtomVM

```bash
# build AtomVM once
git clone https://github.com/atomvm/AtomVM.git && cd AtomVM && mkdir build && cd build
cmake .. && make -j4
export ATOMVM_INSTALL_PREFIX="$PWD"

# in phoenix_micro_example (Postgres for the sample, e.g. docker at :5434)
export PGPORT=5434
export MICRO_PHOENIX_PATH=... MICRO_PHOENIX_LV_PATH=... ECTO_PATH=...  # fork_dep wiring
mix deps.get
mix phoenix.atomvm.packbeam
mix phoenix.atomvm.run          # serves on http://localhost:8080
```

Verified route matrix on the device: `/posts` 200, `/posts/1` 200,
`/posts/9999999` 404, `/posts/abc` 400, `/live/posts` 200, `/live/about` 200,
`/assets/lv.js` 200.

## Using MicroPhoenix as a plain HTTP server

`MicroPhoenix` is also usable on its own (no Phoenix subset): it parses
requests over `:socket` with no external libraries, and the application injects
a router function at boot:

```elixir
defmodule MyApp.Router do
  alias MicroPhoenix.Request

  def route(%Request{method: :get, path: "/"}) do
    {:ok, 200, "text/html", :atomvm.read_priv(:my_app, "www/index.html")}
  end

  def route(%Request{}) do
    {:error, 404}
  end
end

# in your Application.start/2:
MicroPhoenix.Registry.register_router(&MyApp.Router.route/1)
```

`MicroPhoenix.Application` puts the HTTP server into the supervision tree
(`children = [MicroPhoenix]`); `Registry.register_router/1` stores the router
function and it is invoked per request. On AtomVM, read packaged files with
`:atomvm.read_priv/2` — `File.read!/1` is not available there.

## Tests

```bash
mix test
```

Baseline at v0.1.0: 88 tests, 1 known failure (`test/atom_vm/path_compat_test.exs`
expects built `.avm` artifacts). `micro_phoenix_live_view` runs its own suite
separately.

## References

- [AtomVM](https://github.com/atomvm/AtomVM) ·
  [ExAtomVM](https://github.com/atomvm/ExAtomVM)
- Upstream API surfaces we follow:
  [phoenix](https://github.com/phoenixframework/phoenix) ·
  [phoenix_live_view](https://github.com/phoenixframework/phoenix_live_view)
