defmodule GlaPlus.Step6EtsTest do
  @moduledoc """
  ETS tables private to one process, and match specifications: the model's
  result must equal the BEAM's.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag timeout: 600_000
  @compile {:no_warn_undefined, Fix.EtsOps}

  @cases [
    set_basics: [[]],
    ordered_set_order: [[]],
    bags: [[]],
    named_and_keypos: [[]],
    match_object: [[:me], [:other], [:nobody]],
    select: [[[]], [[{:r1, 1}]], [[{:r1, 1}, {:r3, 1}]], [[{:zz, 9}]]],
    select_delete_and_batches: [[]],
    loops_touch_the_table: [[]],
    errors: [[:not_a_tuple], [:no_table], [:deleted]],
    short_circuit: [[]]
  ]

  setup_all do
    Loader.compile_file("test/fixtures/ets_ops.ex")
    :ok
  end

  # Runs in a fresh process so tables do not outlive the call.
  defp beam(fun, args) do
    task =
      Task.async(fn ->
        try do
          {:ok, apply(Fix.EtsOps, fun, args)}
        rescue
          ArgumentError -> {:exit, {:badarg, []}}
        end
      end)

    Task.await(task)
  end

  for {fun, inputs} <- @cases do
    if fun not in [:loops_touch_the_table], do: @tag(:full)

    test "#{fun}: BEAM and model agree on #{length(inputs)} inputs" do
      fun = unquote(fun)
      inputs = unquote(Macro.escape(inputs))

      clients =
        for {args, i} <- Enum.with_index(inputs, 1), do: {:"c#{i}", {Fix.EtsOps, fun, args}}

      r =
        Check.run(%{
          name: "ets_#{fun}",
          files: ["test/fixtures/ets_ops.ex"],
          clients: clients,
          bounds: %{max_mailbox: 1, min_int: 0, max_int: 99},
          props: "scenarios/results_props.tla",
          allow_crash: true,
          observe: true
        })

      assert r.kind in [:pass, :inconclusive], Check.format(r)
      assert r.kind == :pass or r.reason =~ "vacuous", Check.format(r)
      [obs] = r.terminals

      for {args, i} <- Enum.with_index(inputs, 1) do
        model =
          case Value.get(obs, {:mv, "c#{i}"}) do
            ["ok", v] -> {:ok, Value.to_elixir(v)}
            ["exit", v] -> {:exit, Value.to_elixir(v)}
          end

        assert model == beam(fun, args), "#{fun}(#{Enum.map_join(args, ", ", &inspect/1)})"
      end
    end
  end

  test "a table used from another process stops the check as unsupported" do
    Loader.compile_file("test/fixtures/ets_shared.ex")

    r =
      Check.run(%{
        name: "ets_shared",
        files: ["test/fixtures/ets_shared.ex"],
        servers: [srv: {Fix.EtsShared, nil}],
        clients: [c1: {Fix.EtsSharedClient, :peek, [{:pid, :srv}]}],
        bounds: %{max_mailbox: 2, min_int: 0, max_int: 9}
      })

    assert r.kind == :unsupported
    assert r.reason =~ "does not own it"
  end

  test "a named table read from another process is unsupported, not a crash" do
    Loader.compile_file("test/fixtures/ets_shared.ex")

    r =
      Check.run(%{
        name: "ets_named",
        files: ["test/fixtures/ets_shared.ex"],
        servers: [srv: {Fix.EtsNamed, nil}],
        clients: [c1: {Fix.EtsNamedClient, :peek, [{:pid, :srv}]}],
        bounds: %{max_mailbox: 2, min_int: 0, max_int: 9}
      })

    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "does not own it"
  end

  @tag :full
  test "creating a table under a name another process holds fails with badarg" do
    Loader.compile_file("test/fixtures/ets_shared.ex")

    r =
      Check.run(%{
        name: "ets_name_clash",
        files: ["test/fixtures/ets_shared.ex"],
        servers: [srv: {Fix.EtsNamed, nil}],
        clients: [c1: {Fix.EtsNamedClient, :clash, [{:pid, :srv}]}],
        bounds: %{max_mailbox: 2, min_int: 0, max_int: 9},
        props: "scenarios/results_props.tla",
        allow_crash: true,
        observe: true
      })

    [obs] = r.terminals
    assert ["exit", reason] = Value.get(obs, {:mv, "c1"})
    assert Value.to_elixir(reason) == {:badarg, []}
  end

  test "table ids can be compared" do
    r =
      Check.run(%{
        name: "ets_compare_tables",
        files: ["test/fixtures/ets_ops.ex"],
        clients: [c1: {Fix.EtsOps, :compare_tables, []}],
        bounds: %{max_mailbox: 1, min_int: 0, max_int: 9},
        props: "scenarios/results_props.tla",
        observe: true
      })

    [obs] = r.terminals
    assert ["ok", v] = Value.get(obs, {:mv, "c1"})
    assert Value.to_elixir(v) == {false, true, true, true}
  end

  @tag :full
  test "a match-spec guard that leaves the integer range is inconclusive, not a non-match" do
    scenario = fn max ->
      %{
        name: "ets_guard_arithmetic_#{max}",
        files: ["test/fixtures/ets_ops.ex"],
        clients: [c1: {Fix.EtsOps, :guard_arithmetic, []}],
        bounds: %{max_mailbox: 1, min_int: 0, max_int: max},
        props: "scenarios/results_props.tla",
        observe: true
      }
    end

    r = Check.run(scenario.(2))
    assert r.kind == :inconclusive, Check.format(r)
    assert r.reason =~ "bound exceeded"

    r = Check.run(scenario.(3))
    [obs] = r.terminals
    assert ["ok", v] = Value.get(obs, {:mv, "c1"})
    assert Value.to_elixir(v) == [:row]
  end
end
