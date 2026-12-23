defmodule GlaPlus.Step25EffectLoopsTest do
  @moduledoc """
  Functions with effects that call themselves as their last call: receive
  loops, calls in a loop, two functions calling each other, a retry. Each
  result is compared with a run on the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Fix.Loops, Fix.Loops.Num, Fix.Loops.Busy]}

  setup_all do
    Loader.compile_file("test/fixtures/loops.ex")
    :ok
  end

  defp run(name, opts) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "loops_#{name}",
            files: ["test/fixtures/loops.ex"],
            bounds: %{max_mailbox: 4, min_int: 0, max_int: 50, max_timer_fires: 0},
            props: "scenarios/results_props.tla",
            observe: true
          },
          Map.new(opts)
        )
      )

    clients = Keyword.keys(opts[:clients])

    results =
      for obs <- r.terminals || [] do
        for c <- clients do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", _] -> :exit
          end
        end
      end

    {r, Enum.sort(results)}
  end

  # runs the clients as processes and returns what each returned
  defp beam(funs) do
    parent = self()

    pids =
      for {name, _} <- funs, into: %{} do
        {name,
         spawn(fn ->
           fun =
             receive do
               {:run, fun} -> fun
             end

           send(parent, {name, fun.()})
         end)}
      end

    for {name, fun} <- funs, do: send(pids[name], {:run, fn -> fun.(pids) end})
    for {name, _} <- funs, do: receive(do: ({^name, v} -> v))
  end

  @tag :full
  test "a receive loop that collects: every order of two senders" do
    {r, results} =
      run("collect",
        clients: [
          c1: {Fix.Loops, :collector, [3]},
          c2: {Fix.Loops, :feeder, [{:pid, :c1}, [1, 2]]},
          c3: {Fix.Loops, :feeder, [{:pid, :c1}, [9]]}
        ]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)

    assert results ==
             Enum.sort(
               for order <- [[1, 2, 9], [1, 9, 2], [9, 1, 2]], do: [{:got, order}, :fed, :fed]
             )

    assert beam(
             c1: fn _ -> Fix.Loops.collector(3) end,
             c2: &Fix.Loops.feeder(&1.c1, [1, 2]),
             c3: &Fix.Loops.feeder(&1.c1, [9])
           ) in results
  end

  @tag :full
  test "a server written as a receive loop" do
    {r, results} =
      run("cell",
        clients: [c1: {Fix.Loops, :cell, [1]}, c2: {Fix.Loops, :cell_user, [{:pid, :c1}]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{:stopped, 2}, 2]]
    assert beam(c1: fn _ -> Fix.Loops.cell(1) end, c2: &Fix.Loops.cell_user(&1.c1)) in results
  end

  test "GenServer.call in a loop over a list" do
    {r, results} =
      run("ask",
        servers: [s1: {Fix.Loops.Num, 3}, s2: {Fix.Loops.Num, 4}],
        clients: [c1: {Fix.Loops, :asker, [[{:pid, :s1}, {:pid, :s2}]]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[7]]
  end

  @tag :full
  test "two functions that call each other, with a receive between" do
    {r, results} =
      run("ping",
        clients: [c1: {Fix.Loops, :ping, [2, {:pid, :c2}]}, c2: {Fix.Loops, :ponger, [2]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[:done, :done]]
    assert beam(c1: &Fix.Loops.ping(2, &1.c2), c2: fn _ -> Fix.Loops.ponger(2) end) in results
  end

  @tag :full
  test "a retry after a refusal" do
    {r, results} =
      run("retry",
        servers: [s1: {Fix.Loops.Busy, 2}],
        clients: [c1: {Fix.Loops, :retry, [{:pid, :s1}, 0]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{:ok, 2}]]

    {r, results} =
      run("retry_long",
        servers: [s1: {Fix.Loops.Busy, 5}],
        clients: [c1: {Fix.Loops, :retry, [{:pid, :s1}, 0]}]
      )

    assert r.kind == :pass, Check.format(r)
    assert results == [[:gave_up]]
  end

  # unsupported until step 16; see step27_frames_test.exs
  test "a call that is not the last one" do
    {r, results} = run("count", clients: [c1: {Fix.Loops, :count, [2]}])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[Fix.Loops.count(2)]]
  end
end
