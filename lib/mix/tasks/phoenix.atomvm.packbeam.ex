defmodule Mix.Tasks.Phoenix.Atomvm.Packbeam do
  use Mix.Task

  @shortdoc "Generate Phoenix.AtomVM.Boot and pack the app AVM"

  @moduledoc """
  Packs a Phoenix-compatible app for AtomVM without an app-local start module in `lib/`.

  Reads `:atomvm` from the host project's `mix.exs`:

      atomvm: [
        start: Phoenix.AtomVM.Boot,
        router: MyAppWeb.Router,
        endpoint: MyAppWeb.Endpoint,
        repo: MyApp.Repo,
        port: 8080
      ]

  Generates `Phoenix.AtomVM.Boot` into the app ebin (required by ExAtomVM), then runs
  `mix atomvm.packbeam`.
  """

  alias Mix.Project

  @boot_module Phoenix.AtomVM.Boot

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("compile")

    avm_config = Keyword.get(Project.config(), :atomvm) || []

    router =
      Keyword.get(avm_config, :router) ||
        Mix.raise("""
        missing atomvm: [router: ...] in mix.exs

        Example:

            atomvm: [
              start: Phoenix.AtomVM.Boot,
              router: MyAppWeb.Router,
              repo: MyApp.Repo,
              port: 8080
            ]
        """)

    repo = Keyword.get(avm_config, :repo)
    endpoint = Keyword.get(avm_config, :endpoint)
    port = Keyword.get(avm_config, :port, 8080)
    otp_app = Keyword.get(avm_config, :otp_app, Project.config()[:app])

    start = Keyword.get(avm_config, :start, @boot_module)

    unless start == @boot_module do
      Mix.raise("atomvm: [start: ...] must be #{inspect(@boot_module)}, got #{inspect(start)}")
    end

    write_boot_beam!(router, repo, port, otp_app, endpoint)
    Mix.shell().info("Generated #{inspect(@boot_module)} -> #{boot_beam_path()}")

    Mix.Tasks.Phoenix.Atomvm.CompatBeams.ensure_avm_deps!()

    ensure_colocated_stubs!()

    try do
      _ = Mix.Task.rerun("assets.build")
    rescue
      error ->
        Mix.shell().info(
          "warning: assets.build failed (#{Exception.message(error)}); " <>
            "continuing with existing static assets"
        )
    end

    case Mix.Task.run("atomvm.packbeam", args) do
      :ok -> repack_request_id!(start)
      {:ok, _} -> repack_request_id!(start)
      other -> other
    end
  end

  @doc false
  def target_dependency_beams(beams) do
    Enum.reject(beams, fn path ->
      Path.basename(path) in [
        "Elixir.Plug.RequestId.beam",
        "Elixir.Plug.Conn.beam",
        "Elixir.Plug.Conn.Query.beam",
        "Elixir.Plug.Static.beam",
        "Elixir.Plug.Static.InvalidPathError.beam",
        "telemetry.beam"
      ]
    end)
  end

  @doc false
  def repack_request_id!(start) do
    alias ExAtomVM.PackBEAM

    dep_beams =
      Mix.Tasks.Atomvm.Packbeam.runtime_deps_beams()
      |> target_dependency_beams()
      |> Enum.map(&{&1, :beam})

    dep_avms =
      Path.wildcard("avm_deps/*.avm")
      |> Enum.map(&{&1, :avm})

    if not Enum.any?(dep_avms, fn {path, _} -> Path.basename(path) == "plug_request_id.avm" end) do
      Mix.raise("missing AtomVM Plug.RequestId replacement")
    end

    unless Enum.any?(dep_avms, fn {path, _} -> Path.basename(path) == "plug_conn_query.avm" end) do
      Mix.raise("missing AtomVM Plug.Conn.Query replacement")
    end

    unless Enum.any?(dep_avms, fn {path, _} -> Path.basename(path) == "plug_conn.avm" end) do
      Mix.raise("missing AtomVM Plug.Conn replacement")
    end

    unless Enum.any?(dep_avms, fn {path, _} -> Path.basename(path) == "plug_static.avm" end) do
      Mix.raise("missing AtomVM Plug.Static replacement")
    end

    :ok = PackBEAM.make_avm(dep_beams ++ dep_avms, "deps.avm")

    start_beam = "#{start}.beam"

    app_beams =
      Project.compile_path()
      |> File.ls!()
      |> Enum.filter(&String.ends_with?(&1, ".beam"))
      |> List.delete(start_beam)
      |> Enum.map(&{Path.join(Project.compile_path(), &1), :beam})

    inputs =
      [{Path.join(Project.compile_path(), start_beam), :beam_start}] ++
        app_beams ++ [{"deps.avm", :avm}, {"priv.avm", :avm}]

    :ok = PackBEAM.make_avm(inputs, "#{Project.config()[:app]}.avm")
  end

  @doc false
  def write_boot_beam!(router, repo, port, otp_app),
    do: write_boot_beam!(router, repo, port, otp_app, nil)

  @doc false
  def write_boot_beam!(router, repo, port, otp_app, endpoint)
      when is_atom(router) and (is_atom(repo) or is_nil(repo)) and is_integer(port) and
             is_atom(otp_app) and (is_atom(endpoint) or is_nil(endpoint)) do
    opts =
      [port: port, otp_app: otp_app]
      |> then(fn opts -> if repo, do: Keyword.put(opts, :repo, repo), else: opts end)
      |> then(fn opts -> if endpoint, do: Keyword.put(opts, :endpoint, endpoint), else: opts end)
      |> then(fn opts ->
        if repo do
          Keyword.put(opts, :repo_config, atomvm_repo_config(otp_app, repo))
        else
          opts
        end
      end)

    socket_opts = socket_run_opts(endpoint)
    opts = if socket_opts == [], do: opts, else: Keyword.put(opts, :socket, socket_opts)

    source = """
    defmodule #{inspect(@boot_module)} do
      @moduledoc false

      def start do
        Phoenix.AtomVM.run(#{inspect(router)}, #{inspect(opts)})
      end
    end
    """

    compile_boot!(source)
  end

  @doc false
  def socket_run_opts(nil), do: []

  def socket_run_opts(endpoint) do
    Code.ensure_loaded(endpoint)

    unless function_exported?(endpoint, :__phoenix_sockets__, 0) do
      Mix.raise(
        "expected #{inspect(endpoint)}.__phoenix_sockets__/0 — run `mix compile` so the " <>
          "endpoint picks up the Phoenix.Endpoint socket definitions"
      )
    end

    endpoint.__phoenix_sockets__()
    |> Enum.flat_map(fn
      {path, module, opts} when is_binary(path) and is_atom(module) and is_list(opts) ->
        if Code.ensure_loaded?(module) do
          [{path, module, opts}]
        else
          Mix.shell().info(
            "Skipping socket #{inspect(path)}: #{inspect(module)} is not compiled into the project"
          )

          []
        end

      other ->
        Mix.raise("unexpected socket declaration in #{inspect(endpoint)}: #{inspect(other)}")
    end)
  end

  @doc false
  def write_migrate_boot_beam!(repo, migrations, otp_app, migrator_opts \\ [])
      when is_atom(repo) and is_list(migrations) and is_atom(otp_app) and is_list(migrator_opts) do
    opts =
      migrator_opts
      |> Keyword.put(:repo_config, atomvm_repo_config(otp_app, repo, migrator_opts))
      |> Keyword.put_new(:migration_lock, false)

    source = """
    defmodule #{inspect(@boot_module)} do
      @moduledoc false

      def start do
        Phoenix.AtomVM.migrate(
          #{inspect(repo)},
          #{inspect(migrations)},
          #{inspect(opts)}
        )

        # AtomVM has no erlang:halt/1. Mix.Tasks.Ecto.Migrate stops the VM
        # after upstream migrate logs (e.g. "== Migrated" / "Migrations already up").
        :ok
      end
    end
    """

    compile_boot!(source)
  end

  defp compile_boot!(source) do
    File.mkdir_p!(Project.compile_path())

    boot_module = @boot_module
    [{^boot_module, bytecode}] = Code.compile_string(source)
    File.write!(boot_beam_path(), bytecode)
    :ok
  end

  # Bake host Application env into Boot. AtomVM's Application stub has no get_env.
  # Force TCP + single-connection options suitable for AtomVM Postgres.
  def atomvm_repo_config(otp_app, repo, migrator_opts \\ []) do
    pool_size = Keyword.get(migrator_opts, :pool_size, 2)

    Application.get_env(otp_app, repo, [])
    |> Keyword.merge(
      hostname: "127.0.0.1",
      pool_size: pool_size,
      ssl: false,
      pool: DBConnection.ConnectionPool,
      # AtomVM: advisory migration lock path is not reliable; keep unlocked.
      migration_lock: false,
      # Computed on the host Mix node — AtomVM lacks Module.split/Macro.underscore.
      telemetry_prefix: telemetry_prefix(repo)
    )
  end

  defp telemetry_prefix(repo) do
    repo
    |> Module.split()
    |> Enum.map(&(&1 |> Macro.underscore() |> String.to_atom()))
  end

  def boot_beam_path do
    Path.join(Project.compile_path(), "#{Atom.to_string(@boot_module)}.beam")
  end

  defp ensure_colocated_stubs! do
    app = Project.config()[:app]
    dir = Path.join([Mix.Project.build_path(), "phoenix-colocated", to_string(app)])
    File.mkdir_p!(dir)

    css = Path.join(dir, "colocated.css")
    js = Path.join(dir, "index.js")

    unless File.exists?(css), do: File.write!(css, "/* colocated css stub */\n")
    unless File.exists?(js), do: File.write!(js, "export const hooks = {}\n")
    :ok
  end
end
