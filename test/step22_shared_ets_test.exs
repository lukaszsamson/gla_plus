defmodule GlaPlus.Step22SharedEtsTest do
  @moduledoc """
  ETS tables used by more than one process: protection, give_away with
  its transfer message, heirs, and races between two uses of a table.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, RealRuns}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, Fix.ShEts}

  setup_all do
    Loader.compile_file("test/fixtures/shared_ets.ex")
    :ok
  end

  defp run(name, clients, opts \\ []) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "shets_#{name}",
            files: ["test/fixtures/shared_ets.ex"],
            clients: clients,
            bounds: %{max_mailbox: 3, min_int: 0, max_int: 50},
            props: "scenarios/results_props.tla",
            observe: true,
            shared_ets: true
          },
          Map.new(opts)
        )
      )

    results =
      for obs <- r.terminals || [] do
        for {c, _} <- clients do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", _] -> :exit
          end
        end
      end

    {r, Enum.sort(results)}
  end

  defp beam(funs) do
    # (the named tables of one run are gone before the next)
    for _ <- 1..20, uniq: true, do: RealRuns.alone(fn -> beam_once(funs) end)
  end

  defp beam_once(funs) do
    parent = self()

    pids =
      for {name, fun} <- funs do
        {name,
         spawn(fn ->
           receive do
             {:go, peers} -> send(parent, {name, fun.(peers)})
           end
         end)}
      end

    for {_, pid} <- pids, do: send(pid, {:go, Map.new(pids)})

    for {name, _} <- funs do
      receive do
        {^name, r} -> r
      after
        20_000 -> :timeout
      end
    end
  end

  @tag :full
  test "a table given away arrives with its transfer message; the new owner writes" do
    clients = [c1: {Fix.ShEts, :giver, [{:pid, :c2}]}, c2: {Fix.ShEts, :taker, []}]
    {r, results} = run("give", clients)
    assert r.kind == :pass, Check.format(r)
    assert results == [[:gave, {2, true}]]
    assert beam(c1: &Fix.ShEts.giver(&1.c2), c2: fn _ -> Fix.ShEts.taker() end) == results
  end

  test "a table goes to its heir when the owner ends" do
    clients = [c1: {Fix.ShEts, :short_lived, [{:pid, :c2}]}, c2: {Fix.ShEts, :heir, []}]
    {r, results} = run("heir", clients)
    assert r.kind == :pass, Check.format(r)
    assert results == [[:done, {:inherited, [k: :mine]}]]
    assert beam(c1: &Fix.ShEts.short_lived(&1.c2), c2: fn _ -> Fix.ShEts.heir() end) == results
  end

  @tag :full
  test "a protected table can be read by another process, not written" do
    clients = [
      c1: {Fix.ShEts, :named_owner, [{:pid, :c2}]},
      c2: {Fix.ShEts, :reader, [{:pid, :c1}]}
    ]

    {r, results} = run("prot", clients)
    assert r.kind == :pass, Check.format(r)
    assert results == [[:ok, {[a: 1], :not_allowed}]]
    assert beam(c1: &Fix.ShEts.named_owner(&1.c2), c2: &Fix.ShEts.reader(&1.c1)) == results
  end

  test "read then write by two processes: the lost update is found" do
    clients = [
      c1: {Fix.ShEts, :bump_owner, [{:pid, :c2}]},
      c2: {Fix.ShEts, :bump_other, [{:pid, :c1}]}
    ]

    {r, results} = run("bump", clients)
    assert r.kind == :pass, Check.format(r)
    assert results == [[1, :ok], [2, :ok]]
    # the BEAM usually shows only the common one; whatever it shows is in the set
    assert Enum.all?(
             beam(c1: &Fix.ShEts.bump_owner(&1.c2), c2: &Fix.ShEts.bump_other(&1.c1)),
             &(&1 in results)
           )
  end

  test "a write can come between two dynamic reads after a try in a closure" do
    clients = [
      alice: {Fix.ShEts, :read_twice, [Fix.ShEts, {:pid, :bob}]},
      bob: {Fix.ShEts, :bump_other, [{:pid, :alice}]}
    ]

    {r, results} = run("two_reads", clients, checks: [:one_outcome])
    assert r.kind == :counterexample, Check.format(r)
    assert results == [[false, :ok], [true, :ok]]
  end

  test "without shared_ets, use by another process stops the check and says what to set" do
    clients = [
      c1: {Fix.ShEts, :named_owner, [{:pid, :c2}]},
      c2: {Fix.ShEts, :reader, [{:pid, :c1}]}
    ]

    {r, _} = run("off", clients, shared_ets: false)
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "shared_ets: true"
  end
end
