defmodule GlaPlus.Step52StreamsTest do
  @moduledoc """
  Streams and functions as enumerables, through the Enumerable protocol:
  `Enum` over a `Stream` (`map`, `filter`, `unfold`, `take`, `drop`,
  `chunk_every`, `concat`, `with_index`, `take_while`), each function of
  `Enum`, `Stream` and the protocol's implementations from its own
  source. Also closures with effects handed to `Enum.reduce_while/3`,
  `:maps.map/2` and the like. Results are compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.Streams, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/streams.ex")
    :ok
  end

  defp run(fun, exits) do
    r =
      Check.run(%{
        name: "streams_#{fun}",
        files: ["test/fixtures/streams.ex"],
        props: "scenarios/results_props.tla",
        observe: true,
        clients: [c1: {D, fun, []}],
        keep_alive: [:c1],
        expect_exit: exits,
        clock: :quiet,
        timer_budgets: %{idle: 0},
        bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 5}
      })

    results =
      for obs <- r.terminals || [] do
        case Value.get(obs, {:mv, "c1"}) do
          ["ok", v] -> Value.to_elixir(v)
          ["exit", v] -> {:exit, Value.to_elixir(v)}
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  # what the function ends with on the BEAM, in a process of its own
  defp beam(fun) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(D, fun, [])}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
      {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
    end
  end

  for fun <- [:lazy, :unfold, :more] do
    if fun not in [:lazy], do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's" do
      expected = beam(unquote(fun))
      {r, results} = run(unquote(fun), [])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  # (unsupported until step 36; more of these in step62_lazy_effects_test.exs)
  test "a stream whose function has an effect: the effect happens when it is enumerated" do
    {r, results} = run(:run, [])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [:ok]
  end

  describe "closures with effects handed to library functions" do
    setup do
      Loader.compile_file("test/fixtures/hof_more.ex")
      :ok
    end

    for fun <- [:maps_fold, :maps_map, :reduce_while, :map_update, :find, :filter_map] do
      if fun not in [:maps_map], do: @tag(:full)

      test "#{fun}: one outcome, the BEAM's" do
        fun = unquote(fun)
        {pid, ref} = spawn_monitor(fn -> exit({:value, apply(Fix.HofMore, fun, [])}) end)
        expected = receive(do: ({:DOWN, ^ref, :process, ^pid, {:value, v}} -> v))

        r =
          Check.run(%{
            name: "hofmore_#{fun}",
            files: ["test/fixtures/hof_more.ex"],
            props: "scenarios/results_props.tla",
            observe: true,
            clients: [c1: {Fix.HofMore, fun, []}],
            bounds: %{max_mailbox: 8, min_int: 0, max_int: 5000}
          })

        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert [obs] = r.terminals
        assert ["ok", v] = Value.get(obs, {:mv, "c1"})
        assert Value.to_elixir(v) == expected
      end
    end
  end
end
