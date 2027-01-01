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
  @compile {:no_warn_undefined, [Fix.Frames, Fix.TryFx, Fix.TryFx.Srv, :gla_lc]}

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

  @tag :full
  test "a recursive call that is not the last one" do
    assert in_process(fn -> Fix.Frames.count(3) end) == 3
    {r, results} = run("count", clients: [c1: {Fix.Frames, :count, [3]}])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[3]]
  end

  test "recursion deeper than the stack bound is inconclusive, not a pass" do
    {r, _} =
      run("count_deep",
        clients: [c1: {Fix.Frames, :count, [8]}],
        bounds: %{max_mailbox: 8, min_int: 0, max_int: 50, max_timer_fires: 0, max_stack: 3}
      )

    assert r.kind == :inconclusive, Check.format(r)
    assert r.reason =~ "stack bound exceeded"
    assert %{limit: 3, at_overflow?: true, frames: [site, site, site, site]} = r.return_stack
    assert site =~ "Fix.Frames.count/1 at test/fixtures/tryfx.ex:"
    assert Check.format(r) =~ "#{site} (4 frames)"
  end

  @tag :full
  test "the first step can push several return frames before it reaches a send" do
    {r, _} =
      run("burst",
        clients: [c1: {Fix.StackBurst, :start, [:captured_secret]}],
        bounds: %{max_stack: 3}
      )

    assert r.kind == :inconclusive, Check.format(r)
    assert %{limit: 3, frames: [inner, inner, inner, inner, outer]} = r.return_stack
    assert inner =~ "Fix.StackBurst.nest/2 at test/fixtures/tryfx.ex:"
    assert outer =~ "Fix.StackBurst.nest/2 at test/fixtures/tryfx.ex:"
    refute inner == outer
    assert Check.format(r) =~ "5 frames, limit 3"
    refute Check.format(r) =~ "captured_secret"
  end

  @tag :full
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

  @tag :full
  test "a closure with effects called through a variable" do
    assert in_process(fn -> Fix.Frames.with_fun(sink()) end) == {10, 20}

    {r, results} =
      run("with_fun",
        clients: [c1: {Fix.Frames, :with_fun, [{:pid, :c2}]}, c2: {Fix.TryFx, :notes, [2, []]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{10, 20}, [1, 2]]]
  end

  @tag :full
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

  @tag :full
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

  @tag :full
  test "a try around the recursive call: the handler of the right level takes it" do
    assert in_process(fn -> Fix.Frames.deep(3) end) == {:caught_at, 2}
    {r, results} = run("deep", clients: [c1: {Fix.Frames, :deep, [3]}])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{:caught_at, 2}]]
  end

  @tag :full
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

  describe "Erlang comprehensions with effects (local loops in Core Erlang)" do
    setup do
      dir = Path.join(System.tmp_dir!(), "gla_lc_ebin")
      File.mkdir_p!(dir)

      {:ok, :gla_lc} =
        :compile.file(~c"test/fixtures/erl/gla_lc.erl", [:debug_info, {:outdir, to_charlist(dir)}])

      :code.add_patha(to_charlist(dir))
      :code.purge(:gla_lc)
      {:module, :gla_lc} = :code.load_file(:gla_lc)
      %{ebin: dir}
    end

    @tag :full
    test "a send per element, with a filter", %{ebin: ebin} do
      {r, results} =
        run("lc_tell",
          ebin: [ebin],
          modules: [:gla_lc],
          clients: [
            c1: {:gla_lc, :tell_all, [{:pid, :c2}, [1, :skip, 2]]},
            c2: {:gla_lc, :notes, [2, []]}
          ]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[:told, [1, 2]]]

      me = self()
      peer = spawn(fn -> send(me, {:notes, :gla_lc.notes(2, [])}) end)
      assert :gla_lc.tell_all(peer, [1, :skip, 2]) == :told
      assert_receive {:notes, [1, 2]}, 10_000
    end

    @tag :full
    test "erlang:apply/3 with the arguments written out", %{ebin: ebin} do
      assert :gla_lc.via_apply(:gla_lc, :double, 4) == 8

      {r, results} =
        run("lc_apply",
          ebin: [ebin],
          modules: [:gla_lc],
          clients: [c1: {:gla_lc, :via_apply, [:gla_lc, :double, 4]}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[8]]
    end

    @tag :full
    test "catch Expr", %{ebin: ebin} do
      assert :gla_lc.old_catch(:thrown) == :value
      assert :gla_lc.old_catch(:exited) == {:EXIT, :reason}
      assert {:EXIT, {:bad, _stack}} = :gla_lc.old_catch(:failed)
      assert {:EXIT, {:noproc, _}} = :gla_lc.old_catch({:send, self()})

      for {arg, value} <- [
            thrown: :value,
            exited: {:EXIT, :reason},
            failed: {:EXIT, {:bad, []}},
            fine: :fine
          ] do
        {r, results} =
          run("lc_catch_#{arg}",
            ebin: [ebin],
            modules: [:gla_lc],
            clients: [c1: {:gla_lc, :old_catch, [arg]}]
          )

        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert results == [[value]]
      end

      # around effects: a send, and a call to a name nobody has
      {r, results} =
        run("lc_catch_send",
          ebin: [ebin],
          modules: [:gla_lc],
          clients: [
            c1: {:gla_lc, :old_catch, [{:send, {:pid, :c2}}]},
            c2: {:gla_lc, :notes, [1, []]}
          ]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [[{:EXIT, {:noproc, {:gen_server, :call, [:nobody_here, :x]}}}, [1]]] = results
    end

    @tag :full
    test "a call per element, the answers collected on the way back", %{ebin: ebin} do
      assert :gla_lc.ask_all([srv(3), srv(4)]) == [3, 4]

      {r, results} =
        run("lc_ask",
          ebin: [ebin],
          modules: [:gla_lc],
          servers: [s1: {Fix.TryFx.Srv, 3}, s2: {Fix.TryFx.Srv, 4}],
          clients: [c1: {:gla_lc, :ask_all, [[{:pid, :s1}, {:pid, :s2}]]}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[[3, 4]]]
    end
  end

  @tag :full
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
