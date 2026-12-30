defmodule GlaPlus.Step47PubSubTest do
  @moduledoc """
  Phoenix.PubSub (phoenix_pubsub 79d97f0) with its default adapter, PG2,
  unmodified, on one node: `Phoenix.PubSub.Supervisor` (rest_for_one)
  starts the registry and the adapter's supervisor, whose worker joins
  its `:pg` group. `Registry` and `:pg` are the model's
  (`GlaPlus.Models`); everything of phoenix_pubsub is the library's.

  Stubbed: `Module.concat/2`, `Code.ensure_loaded?/1` and
  `:erlang.phash2/2` (the adapter's pick among its broadcast groups, of
  which there is one). Compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :upstream
  @moduletag :capture_log
  @moduletag timeout: 1_800_000
  @compile {:no_warn_undefined, [Fix.PS]}
  @file_ "test/fixtures/pubsub.ex"

  setup_all do
    ebin = Upstream.ebin(:phoenix_pubsub)
    Loader.compile_file(@file_)
    {:ok, ebin: ebin}
  end

  # clients: [name: {fun, args}], an argument that names a client is its pid
  defp model(name, ebin, clients) do
    names = Keyword.keys(clients)

    arg = fn a -> if a in names, do: {:pid, a}, else: a end

    r =
      Check.run(%{
        name: "pubsub_#{name}",
        files: [@file_],
        ebin: [ebin],
        modules: [
          Phoenix.PubSub,
          Phoenix.PubSub.Supervisor,
          Phoenix.PubSub.PG2,
          Phoenix.PubSub.PG2Worker
        ],
        clients:
          [boot: {Fix.PS, :boot, [Enum.map(names, &{:pid, &1})]}] ++
            for({c, {f, args}} <- clients, do: {c, {Fix.PS, f, Enum.map(args, arg)}}),
        keep_alive: [:boot],
        clock: :quiet,
        stubs: %{
          {Module, :concat, 2} => {Fix.PS.Stubs, :concat},
          {Code, :ensure_loaded?, 1} => {Fix.PS.Stubs, :loaded?},
          {:erlang, :phash2, 2} => {Fix.PS.Stubs, :phash2}
        },
        timer_budgets: %{idle: 0},
        bounds: %{max_mailbox: 5, min_int: 0, max_int: 5000, max_spawns: 8},
        props: "scenarios/results_props.tla",
        observe: true,
        timeout: 900
      })

    results =
      for obs <- r.terminals || [] do
        for c <- names do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", v] -> {:exit, Value.to_elixir(v)}
          end
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  # the same processes on the BEAM
  defp beam(clients) do
    me = self()
    names = Keyword.keys(clients)

    pids =
      for {c, {f, args}} <- clients do
        {c,
         spawn(fn ->
           pids = receive(do: ({:pids, pids} -> pids))
           args = Enum.map(args, &if(&1 in names, do: pids[&1], else: &1))
           send(me, {c, apply(Fix.PS, f, args)})
         end)}
      end

    for {_, p} <- pids, do: send(p, {:pids, pids})

    boot =
      spawn(fn ->
        Fix.PS.boot(Keyword.values(pids))
        receive(do: (:stop -> :ok))
      end)

    results =
      for c <- names do
        receive do
          {^c, v} -> v
        after
          5000 -> :waiting
        end
      end

    ref = Process.monitor(boot)
    Process.exit(boot, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}, 10_000
    wait_gone(Phoenix.PubSub)
    wait_gone(Fix.PS.Bus)
    results
  end

  defp wait_gone(name) do
    if Process.whereis(name) do
      Process.sleep(5)
      wait_gone(name)
    end
  end

  for {name, clients} <- [
        one: [c1: {:sub, [:c2]}, c2: {:pub, [1]}],
        two: [c1: {:sub, [:c3]}, c2: {:sub, [:c3]}, c3: {:pub, [2]}],
        from: [c1: {:sub, [:c2]}, c2: {:pub_from, []}]
      ] do
    test "#{name}: one outcome, the BEAM's", %{ebin: ebin} do
      clients = unquote(Macro.escape(clients))
      expected = beam(clients)
      {r, results} = model(unquote(name), ebin, clients)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  # nothing orders the two: the message is there for a subscriber that was
  # in time, and is not for one that came late
  test "a broadcast that races the subscription: both outcomes", %{ebin: ebin} do
    clients = [c1: {:sub_maybe, []}, c2: {:pub_now, []}]
    expected = beam(clients)
    {r, results} = model("race", ebin, clients)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert expected in results
    assert results == [[:nothing, :ok], [{:news, 3}, :ok]]
  end
end
