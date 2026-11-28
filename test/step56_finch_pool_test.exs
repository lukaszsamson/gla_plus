defmodule GlaPlus.Step56FinchPoolTest do
  @moduledoc """
  A protocol that did not drive the implementation: Finch's HTTP/1 pool
  (finch 0.21.0, `Finch.HTTP1.Pool` over NimblePool 1.1.0), unmodified.
  It keeps itself in a `Registry`, its metrics in `atomics` behind a
  `persistent_term`, and starts its connections lazily.

  Replaced: the connection (`Finch.HTTP1.Conn`, which is Mint
  underneath), telemetry and the clock.

  The property is about the pool's metrics when a client dies: a client
  is killed while it has the connection; the next client is served, and
  afterwards the pool counts no connection in use. A mutant of the pool
  that forgets the death in its count is caught.

  Needs a compiled finch and nimble_pool with debug information. The
  tests do not fetch them: `GLA_FINCH_EBIN` and `GLA_NIMBLE_POOL_EBIN`
  name the directories, and the cases are skipped when there is none.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Fix.Finch, Fix.Finch.Conn]}
  @file_ "test/fixtures/finch_pool.ex"
  @local "/Users/lukaszsamson/phoenix_test/bandit"

  defp ebins do
    finch = System.get_env("GLA_FINCH_EBIN") || Path.join(@local, "_build/dev/lib/finch/ebin")

    pool =
      System.get_env("GLA_NIMBLE_POOL_EBIN") ||
        Path.join(@local, "_build/dev/lib/nimble_pool/ebin")

    if File.exists?(Path.join(finch, "Elixir.Finch.HTTP1.Pool.beam")) and
         File.exists?(Path.join(pool, "Elixir.NimblePool.beam")),
       do: [finch, pool]
  end

  # The pool with one line taken out: the count of connections in use is
  # not corrected when a client that had one dies.
  defp mutant_ebin([finch, pool]) do
    source =
      System.get_env("GLA_FINCH_POOL_SOURCE") ||
        Path.join(@local, "deps/finch/lib/finch/http1/pool.ex")

    dir = Path.join([GlaPlus.TLC.work_dir(), "mutants", "finch_pool_forgets"])
    target = Path.join(dir, "Elixir.Finch.HTTP1.Pool.beam")

    unless File.exists?(target) do
      File.mkdir_p!(dir)
      text = File.read!(source)

      line =
        "    %__MODULE__.State{metric_ref: metric_ref} = pool_state\n    PoolMetrics.maybe_add(metric_ref, in_use_connections: -1)\n    :ok\n"

      [before, rest] = String.split(text, "def handle_cancelled(:checked_out", parts: 2)
      assert rest =~ line
      rest = String.replace(rest, line, "    _ = pool_state\n    :ok\n", global: false)
      path = Path.join(dir, "pool.ex")
      File.write!(path, before <> "def handle_cancelled(:checked_out" <> rest)

      {out, 0} =
        System.cmd(
          "elixirc",
          ["--ignore-module-conflict", "-pa", finch, "-pa", pool, "-o", dir, path],
          stderr_to_stdout: true
        )

      assert File.exists?(target), out
    end

    dir
  end

  setup_all do
    case ebins() do
      nil ->
        {:ok, ebins: nil}

      ebins ->
        Enum.each(ebins, &Code.prepend_path/1)
        Loader.compile_file(@file_)
        {:ok, ebins: ebins}
    end
  end

  defp model(name, ebins, clients, opts) do
    c = Fix.Finch.Conn
    st = Fix.Finch.Stubs
    names = Keyword.keys(clients)

    r =
      Check.run(%{
        name: "finch_#{name}",
        files: [@file_],
        ebin: ebins,
        modules: [Finch.HTTP1.Pool, Finch.HTTP1.PoolMetrics, Finch.HTTP1.Conn, NimblePool],
        clients:
          [boot: {Fix.Finch, :boot, [Enum.map(names, &{:pid, &1})]}] ++
            for({n, {f, args}} <- clients, do: {n, {Fix.Finch, f, Enum.map(args, &{:pid, &1})}}),
        keep_alive: [:boot],
        expect_exit: Keyword.get(opts, :expect_exit, []),
        clock: :quiet,
        stubs: %{
          {Finch.HTTP1.Conn, :connect, 2} => {c, :connect},
          {Finch.HTTP1.Conn, :transfer, 2} => {c, :transfer},
          {Finch.HTTP1.Conn, :open?, 1} => {c, :open?},
          {Finch.HTTP1.Conn, :set_mode, 2} => {c, :set_mode},
          {Finch.HTTP1.Conn, :discard, 2} => {c, :discard},
          {Finch.HTTP1.Conn, :close, 1} => {c, :close},
          {Finch.HTTP1.Conn, :request, 8} => {c, :request},
          {Finch.Telemetry, :start, 2} => {st, :start},
          {Finch.Telemetry, :stop, 4} => {st, :stop},
          {Finch.Telemetry, :exception, 6} => {st, :exception},
          {Finch.Telemetry, :event, 3} => {st, :event},
          {System, :monotonic_time, 0} => {st, :monotonic_time},
          {System, :monotonic_time, 1} => {st, :monotonic_time},
          {:erlang, :monotonic_time, 0} => {st, :monotonic_time},
          {:erlang, :monotonic_time, 1} => {st, :monotonic_time}
        },
        timer_budgets: %{idle: 0},
        bounds: %{max_mailbox: 5, min_int: -5, max_int: 20_000, max_timer_fires: 0, max_spawns: 4},
        props: "scenarios/results_props.tla",
        observe: true,
        timeout: 600
      })

    results =
      for obs <- r.terminals || [] do
        for n <- names do
          case Value.get(obs, {:mv, "#{n}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", v] -> {:exit, Value.to_elixir(v)}
          end
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  # The same processes on the BEAM, with the connection and telemetry
  # replaced there too: two modules of those names that hand over to the
  # fixture's.
  defp beam(clients) do
    replace = """
    defmodule Finch.HTTP1.Conn do
      def new(scheme, host, port, opts, parent) do
        %{scheme: scheme, host: host, port: port, opts: opts.conn_opts, parent: parent,
          last_checkin: System.monotonic_time(), max_idle_time: opts.conn_max_idle_time, mint: nil}
      end

      defdelegate connect(conn, name), to: Fix.Finch.Conn
      defdelegate transfer(conn, pid), to: Fix.Finch.Conn
      defdelegate open?(conn), to: Fix.Finch.Conn
      defdelegate set_mode(conn, mode), to: Fix.Finch.Conn
      defdelegate discard(conn, message), to: Fix.Finch.Conn
      defdelegate close(conn), to: Fix.Finch.Conn
      defdelegate request(conn, req, acc, fun, name, rt, qt, idle), to: Fix.Finch.Conn
      def reusable?(_conn, _idle_time), do: true
    end

    defmodule Finch.Telemetry do
      def start(_event, _meta \\\\ %{}, _extra \\\\ %{}), do: 0
      def stop(_event, _start, _meta \\\\ %{}, _extra \\\\ %{}), do: :ok
      def exception(_event, _start, _kind, _reason, _stack, _meta \\\\ %{}, _extra \\\\ %{}), do: :ok
      def event(_event, _measurements, _meta), do: :ok
    end
    """

    Code.put_compiler_option(:ignore_module_conflict, true)
    Code.compile_string(replace)
    me = self()
    names = Keyword.keys(clients)

    pids =
      for {n, {f, args}} <- clients do
        {n,
         spawn(fn ->
           pids = receive(do: ({:pids, pids} -> pids))
           send(me, {n, apply(Fix.Finch, f, Enum.map(args, &pids[&1]))})
         end)}
      end

    refs = for {n, p} <- pids, into: %{}, do: {Process.monitor(p), n}
    for {_, p} <- pids, do: send(p, {:pids, pids})

    boot =
      spawn(fn ->
        Fix.Finch.boot(Keyword.values(pids))
        receive(do: (:stop -> :ok))
      end)

    results =
      for n <- names do
        receive do
          {^n, v} ->
            v

          {:DOWN, ref, _, _, reason}
          when is_map_key(refs, ref) and :erlang.map_get(ref, refs) == n ->
            {:exit, reason}
        after
          5000 -> :waiting
        end
      end

    ref = Process.monitor(boot)
    Process.exit(boot, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}

    for m <- [Finch.HTTP1.Conn, Finch.Telemetry] do
      :code.purge(m)
      :code.delete(m)
    end

    wait_gone(Fix.Finch.Reg)
    results
  end

  defp wait_gone(name) do
    if Process.whereis(name) do
      Process.sleep(5)
      wait_gone(name)
    end
  end

  @ok {:ok, [{:status, 200}, :get]}

  for {name, clients, exits} <- [
        {"one", [c1: {:get, []}], []},
        {"count", [c1: {:get_and_count, []}], []},
        {"two", [c1: {:get, []}, c2: {:get, []}], []},
        {"kill", [c1: {:hold, [:c2]}, c2: {:kill_then_get, [:c1]}], [c1: :killed]}
      ] do
    test "#{name}: one outcome, the BEAM's", %{ebins: ebins} do
      if ebins do
        clients = unquote(Macro.escape(clients))
        expected = beam(clients)
        {r, results} = model(unquote(name), ebins, clients, expect_exit: unquote(exits))
        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert results == [expected]
      end
    end
  end

  test "a client killed with the connection: the next is served and nothing counts as in use",
       %{ebins: ebins} do
    if ebins do
      clients = [c1: {:hold, [:c2]}, c2: {:kill_then_get, [:c1]}]
      {r, results} = model("kill", ebins, clients, expect_exit: [c1: :killed])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      # {in use, available}
      assert results == [[{:exit, :killed}, {@ok, {0, 1}}]]
    end
  end

  test "the mutant that forgets the death in its count is caught", %{ebins: ebins} do
    if ebins do
      [_finch, pool] = ebins
      clients = [c1: {:hold, [:c2]}, c2: {:kill_then_get, [:c1]}]

      {r, results} =
        model("kill_mutant", [mutant_ebin(ebins) | ebins] -- [], clients,
          expect_exit: [c1: :killed]
        )

      _ = pool
      assert r.kind == :pass, Check.format(r)
      # the request is still served, and one connection is in use for ever
      assert results == [[{:exit, :killed}, {@ok, {1, 0}}]]
    end
  end
end
