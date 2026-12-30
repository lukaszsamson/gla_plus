Code.require_file("fixtures/step216.ex", __DIR__)

defmodule GlaPlus.Step216TimersTest do
  # A timer that is due fires whatever is on its way (step 216): beside
  # processes that talk for ever `eventually:` had a counterexample that no
  # BEAM has, and runs in which a timer is first were not explored.
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, TwoNodes}
  alias Fix.Step216.{Live, Nodes}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000
  @fixture "test/fixtures/step216.ex"
  @done [{Live, :done, [:alice]}]
  @talk [nodes: [left: [:alice, :pinger], right: [:ponger]]]

  defp run(name, opts) do
    Check.run(
      Map.merge(%{name: "step216_#{name}", files: [@fixture], timeout: 200}, Map.new(opts))
    )
  end

  # alice does `what`, two others talk for ever
  defp talk(name, what, opts) do
    run(
      "talk_#{name}",
      Keyword.merge(
        [
          clients: [
            alice: {Live, what, []},
            pinger: {Live, :ping, [{:pid, :ponger}]},
            ponger: {Live, :pong, [{:pid, :pinger}]}
          ],
          eventually: @done
        ],
        opts
      )
    )
  end

  defp passes(r), do: assert(r.kind == :pass and r.exhaustive, Check.format(r))

  describe "eventually: beside processes that never stop talking" do
    test "a timer, between two nodes" do
      passes(talk("two", :waits, @talk))
    end

    @tag :full
    test "with the clock, with async_signals, and leads_to:" do
      for {name, what, opts} <- [
            {"clock", :waits, @talk ++ [clock: true]},
            {"after", :waits_after, @talk ++ [clock: true]},
            {"async", :waits, @talk ++ [async_signals: true]},
            {"all_clock", :waits, [async_signals: :all, clock: true]},
            {"all_after", :waits_after, [async_signals: :all, clock: true]},
            {"leads", :waits,
             @talk ++ [eventually: [], leads_to: [{{Live, :started}, hd(@done)}]]}
          ],
          do: passes(talk(name, what, opts))
    end

    @tag :full
    test "what a :pg scope tells of the end of a member" do
      passes(talk("pg", :member, @talk))
    end

    test "the DOWN message of a process that was gone, with async_signals" do
      passes(
        run("late",
          nodes: [left: [:alice], right: [:bob]],
          async_signals: true,
          clients: [alice: {Live, :hears, [{:pid, :bob}]}, bob: {Live, :pong, []}],
          eventually: @done
        )
      )
    end

    @tag :full
    test "exit signals and links inside a node" do
      for async <- [false, true, :all], {carol, bob} <- [exits: :traps, links: :pong] do
        passes(
          run("signals_#{carol}_#{async}",
            async_signals: async,
            clients: [
              alice: {Live, :waits, []},
              bob: {Live, bob, []},
              carol: {Live, carol, [{:pid, :bob}]}
            ],
            eventually: @done
          )
        )
      end
    end

    test "a timer that nobody starts is still missed" do
      r = talk("never", :idle, @talk)
      assert r.kind == :counterexample and is_integer(r.loop), Check.format(r)
      refute r.reason =~ "no time passes"
    end

    test "clock: :quiet lets no time pass there, and the result says so" do
      r = talk("quiet", :waits, clock: :quiet)
      assert r.kind == :counterexample and is_integer(r.loop), Check.format(r)
      assert r.reason =~ "in which no time passes, though a timer or a timeout waits"
      assert Enum.any?(r.assumptions, &(&1 =~ "beside processes that never rest no time passes"))
    end
  end

  describe "a timer before what is on its way" do
    defp two(name, left, right) do
      run(name,
        nodes: [left: [:alice], right: [:bob]],
        clients: [alice: {Nodes, left, [{:pid, :bob}]}, bob: {Nodes, right, [{:pid, :alice}]}],
        keep_alive: [:alice, :bob],
        observe: {Nodes, :results}
      )
    end

    test "a message that is lost with the link that the timer cuts" do
      r = two("cuts", :cuts, :hears)
      passes(r)
      assert Enum.sort(r.terminals) == [{{:ok, :cut}, {:ok, :got}}, {{:ok, :cut}, {:ok, :lost}}]
    end

    @tag :full
    test "a DOWN message between two nodes: the model has it, and real nodes show it" do
      r = two("watches", :watches, :kills)
      passes(r)
      ends = for first <- [:down, :timer], do: {{:ok, first}, {:ok, :killed}}
      assert Enum.sort(r.terminals) == ends

      dir = Path.join(System.tmp_dir!(), "gla_step216_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(dir) end)
      :ok = TwoNodes.compile(dir, [@fixture])

      RealRuns.shows(
        fn -> RealRuns.two(dir, Nodes, :watches, :kills_linked) end,
        {{:ok, :timer}, {:ok, :killed}},
        ends
      )
    end

    test "a DOWN message inside a node, with async_signals" do
      ends = fn async ->
        r =
          run("after_death_#{async}",
            async_signals: async,
            clients: [alice: {Nodes, :after_death, [{:pid, :bob}]}, bob: {Nodes, :rests, []}],
            expect_exit: [bob: :killed],
            observe: {Nodes, :results}
          )

        passes(r)
        for {{:ok, first}, _} <- r.terminals, do: first
      end

      assert ends.(false) == [:down]
      assert Enum.sort(ends.(true)) == [:down, :timer]
    end

    @tag :full
    test "... as on the BEAM" do
      me = self()

      RealRuns.shows(
        fn ->
          spawn(Nodes, :linked, [me])
          Nodes.after_death(receive(do: ({:ready, pid} -> pid)))
        end,
        :timer,
        [:down, :timer]
      )
    end

    @tag :full
    test "real nodes: the timer comes beside two that talk" do
      dir = Path.join(System.tmp_dir!(), "gla_step216_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(dir) end)
      :ok = TwoNodes.compile(dir, [@fixture])

      for _ <- 1..5 do
        assert RealRuns.two(dir, Live, :left, :right) == {{:ok, :woken}, {:ok, :stopped}}
      end
    end
  end

  describe "the stop of a node" do
    defp stop(name),
      do:
        run(name,
          nodes: [left: [:alice], right: [:bob]],
          clients: [alice: {Nodes, name, [{:pid, :bob}]}, bob: {Nodes, :rests, []}],
          keep_alive: [:alice, :bob],
          observe: {Nodes, :results}
        )

    test "that the link is gone at once is an assumption, with two nodes too" do
      r = stop(:stops)
      passes(r)
      assert Enum.any?(r.assumptions, &(&1 =~ "a node that stops: the link to it is gone when"))
      refute Enum.any?(two("no_stop", :cuts, :hears).assumptions, &(&1 =~ "a node that stops: "))
    end

    @tag :full
    test "code that waits for nodedown sees the same on real nodes" do
      r = stop(:stops_told)
      passes(r)
      dir = Path.join(System.tmp_dir!(), "gla_step216_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(dir) end)
      :ok = TwoNodes.compile(dir, [@fixture])
      for _ <- 1..2, do: assert([RealRuns.two(dir, Nodes, :stops_told, :park)] == r.terminals)
    end
  end
end
