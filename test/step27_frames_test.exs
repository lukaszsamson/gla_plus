defmodule GlaPlus.Step27FramesTest do
  @moduledoc """
  Return frames: a function with effects called from a place that is not
  its last call, and closures with effects called through a variable. The
  rest of the caller waits in a frame while the callee runs as process
  code. Results are compared with runs on the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Fix.Frames, Fix.TryFx, Fix.TryFx.Srv]}

  setup_all do
    Loader.compile_file("test/fixtures/tryfx.ex")
    :ok
  end

  defp run(name, opts) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "frames_#{name}",
            files: ["test/fixtures/tryfx.ex"],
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

  defp srv(n) do
    {:ok, pid} = GenServer.start(Fix.TryFx.Srv, n)
    pid
  end

  defp in_process(fun) do
    {pid, ref} = spawn_monitor(fn -> exit({:returned, fun.()}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:returned, v}} -> v
      {:DOWN, ^ref, :process, ^pid, _} -> :exit
    end
  end

  defp sink, do: spawn(fn -> Process.sleep(:infinity) end)

  test "a recursive call that is not the last one" do
    assert in_process(fn -> Fix.Frames.count(3) end) == 3
    {r, results} = run("count", clients: [c1: {Fix.Frames, :count, [3]}])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[3]]
  end

  test "a receive at every level, the result built on the way back" do
    {r, results} =
      run("gather",
        clients: [
          c1: {Fix.Frames, :gather, [3]},
          c2: {Fix.Frames, :feed, [{:pid, :c1}, [1, 2]]},
          c3: {Fix.Frames, :feed, [{:pid, :c1}, [9]]}
        ]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)

    assert results ==
             Enum.sort(for order <- [[1, 2, 9], [1, 9, 2], [9, 1, 2]], do: [order, :fed, :fed])
  end

  test "a closure with effects called through a variable" do
    assert in_process(fn -> Fix.Frames.with_fun(sink()) end) == {10, 20}

    {r, results} =
      run("with_fun",
        clients: [c1: {Fix.Frames, :with_fun, [{:pid, :c2}]}, c2: {Fix.TryFx, :notes, [2, []]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{10, 20}, [1, 2]]]
  end

  test "which closure runs is decided at run time" do
    for {which, value, notes} <- [{:loud, :said, [5, :end]}, {:quiet, :silent, [:end]}] do
      assert in_process(fn -> Fix.Frames.pick(sink(), which) end) == value

      {r, results} =
        run("pick_#{which}",
          clients: [
            c1: {Fix.Frames, :pick, [{:pid, :c2}, which]},
            c2: {Fix.TryFx, :notes, [length(notes), []]}
          ]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[value, notes]]
    end
  end

  test "a closure that calls a server" do
    assert in_process(fn -> Fix.Frames.ask_through(srv(4)) end) == 8

    {r, results} =
      run("ask",
        servers: [s1: {Fix.TryFx.Srv, 4}],
        clients: [c1: {Fix.Frames, :ask_through, [{:pid, :s1}]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[8]]
  end

  test "an exception out of a closure with effects: caught by the caller, or the process ends" do
    assert in_process(fn -> Fix.Frames.closure_raises(sink()) end) == {:caught, 1}
    assert in_process(fn -> Fix.Frames.closure_raises_uncaught(sink()) end) == :exit

    {r, results} =
      run("raises",
        clients: [
          c1: {Fix.Frames, :closure_raises, [{:pid, :c2}]},
          c2: {Fix.TryFx, :notes, [1, []]}
        ]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{:caught, 1}, [1]]]

    {r, _} =
      run("raises_uncaught",
        clients: [
          c1: {Fix.Frames, :closure_raises_uncaught, [{:pid, :c2}]},
          c2: {Fix.TryFx, :notes, [1, []]}
        ]
      )

    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "NoCrash"
  end

  test "a try around the recursive call: the handler of the right level takes it" do
    assert in_process(fn -> Fix.Frames.deep(3) end) == {:caught_at, 2}
    {r, results} = run("deep", clients: [c1: {Fix.Frames, :deep, [3]}])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{:caught_at, 2}]]
  end

  test "a call to a server that is gone, inside a closure, caught by the caller" do
    assert in_process(fn -> Fix.Frames.call_in_closure(srv(1)) end) == :caught

    {r, results} =
      run("call_in_closure",
        servers: [s1: {Fix.TryFx.Srv, 1}],
        clients: [c1: {Fix.Frames, :call_in_closure, [{:pid, :s1}]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[:caught]]
  end

  test "read and write of a shared table inside one closure: the lost update is found" do
    {r, results} =
      run("bump",
        clients: [
          c1: {Fix.Frames, :bump_owner, [{:pid, :c2}]},
          c2: {Fix.Frames, :bump_other, [{:pid, :c1}]}
        ],
        shared_ets: true
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[1, :ok], [2, :ok]]
  end
end
