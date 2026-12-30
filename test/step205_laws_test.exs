Code.require_file("fixtures/laws205.ex", __DIR__)

defmodule GlaPlus.Step205LawsTest do
  # What one operation leaves behind (Laws.resources_released/2) and a request
  # that goes to an owner of before (Laws.no_stale_routing/2). Each program is
  # there wrong and mended, in the model and on the BEAM.
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, Operation}

  @moduletag timeout: 300_000
  alias Fix.{Leaves205, Routes205}

  @files ["test/fixtures/laws205.ex"]

  defp leaves(name, client, args, extra) do
    Check.run(
      Map.merge(
        %{
          name: "step205_#{name}",
          files: @files,
          servers: [server: {Leaves205, 0}],
          clients: [alice: {Leaves205, client, args}],
          keep_alive: [:alice]
        },
        Map.new(extra)
      )
    )
  end

  defp routes(name, how, again?, extra) do
    Check.run(
      Map.merge(
        %{
          name: "step205_#{name}",
          files: @files,
          servers: [ownera: {Routes205, :old}, ownerb: {Routes205, :new}],
          clients: [
            boss:
              {Routes205, :hand_over,
               [{:pid, :ownera}, {:pid, :ownerb}, how, {:pid, :alice}, false]},
            alice: {Routes205, :client, [again?, false]}
          ],
          keep_alive: [:alice, :boss],
          expect_exit: if(how == :kill, do: [ownera: :killed], else: []),
          invariants: [Laws.no_stale_routing({Routes205, :owners}, operations: [:ask])]
        },
        Map.new(extra)
      )
    )
  end

  defp passes(r), do: assert(r.kind == :pass and r.exhaustive, Check.format(r))

  defp fails(r, property) do
    assert {r.kind, r.property} == {:counterexample, "GlaPlus.Operation.#{property}"},
           Check.format(r)

    r.reason
  end

  @server {:pid, :server}

  describe "resources_released" do
    test "a late answer is a leftover of the question, and none comes to an alias that is closed" do
      opts = [
        invariants: [Laws.resources_released([:ask])],
        cover: [over: Laws.covers_operation(:ask)]
      ]

      reason = fails(leaves("ask", :ask, [@server, false], opts), "released/4")
      assert reason =~ ~r/operation :ask of alice is over \(step \d+\) and left the message/
      assert reason =~ ~r/arrived in step \d+ \(its reference was made in step \d+\)/

      passes(leaves("ask_mended", :ask, [@server, true], opts))
    end

    @tag :full
    test "with async_signals, on two nodes, and beside Laws.answered/1" do
      law = [invariants: [Laws.resources_released([:ask])]]

      for {name, extra} <- [
            async: [async_signals: true],
            nodes: [nodes: [a: [:alice], b: [:server]]],
            answered: [leads_to: Laws.answered(server: [:alice])]
          ] do
        fails(leaves("ask_#{name}", :ask, [@server, false], law ++ extra), "released/4")
        # (:answered: the program has no call, so that law sees nothing)
        r = leaves("ask_#{name}_mended", :ask, [@server, true], law ++ extra)
        if name == :answered, do: assert(r.kind == :not_covered), else: passes(r)
      end
    end

    test "the message of a timer that fired before it was cancelled" do
      opts = [
        invariants: [Laws.resources_released([:deadline])],
        bounds: %{max_timer_fires: 1},
        cover: [over: Laws.covers_operation(:deadline)]
      ]

      reason = fails(leaves("deadline", :deadline, [@server, false], opts), "released/4")
      assert reason =~ "left the message :deadline in its mailbox"
      passes(leaves("deadline_mended", :deadline, [@server, true], opts))
    end

    test "every kind is found, by name and step, also of an operation that raised" do
      all = [finally: [Laws.resources_released()], bounds: %{max_timer_fires: 0}]
      reason = fails(leaves("every", :every, [@server, false], all), "released/4")

      for {operation, left} <- [
            {"{:monitors, :one}", "the monitor #Ref"},
            {"{:aliases, :one}", "the alias #Ref"},
            {"{:timers, :one}", "the timer #Ref"},
            {"{:links, :one}", "the link to #PID<server>, made"},
            {"{:tables, :one}", "the table #ETS"},
            {"{:names, :one}", "the name :fix205_name, registered"},
            {":raises", "the monitor #Ref"}
          ] do
        assert reason =~
                 ~r/operation #{Regex.escape(operation)} of alice is over \(step \d+\) and left #{Regex.escape(left)}[^;]* in step \d+/
      end

      # (what the process made before and after its operations is not theirs)
      assert length(String.split(reason, " and left ")) == 8

      passes(
        leaves("every_mended", :every, [@server, true],
          invariants: [Laws.resources_released()],
          bounds: %{max_timer_fires: 1}
        )
      )
    end

    test "allow: lets one kind stay, or one kind of one operation" do
      kinds = [:monitors, :aliases, :timers, :links, :tables, :names]

      run = fn name, allow ->
        leaves(name, :every, [@server, false],
          finally: [Laws.resources_released(:all, allow: allow)],
          bounds: %{max_timer_fires: 0}
        )
      end

      # (max_timer_fires: 0 leaves a timer that never fires: such a pass is
      # not exhaustive)
      assert run.("allow_all", kinds).kind == :pass
      reason = fails(run.("allow_but_links", kinds -- [:links]), "released/4")
      assert length(String.split(reason, " and left ")) == 2
      assert reason =~ "link to"

      assert run.("allow_of", [{:raises, :monitors}, {:monitors, :monitors} | tl(kinds)]).kind ==
               :pass

      reason = fails(run.("allow_of_one", [{:monitors, :monitors} | tl(kinds)]), "released/4")
      assert reason =~ "operation :raises"
    end

    test "only the operations that are named count" do
      passes(
        leaves("others", :ask, [@server, false], invariants: [Laws.resources_released([:other])])
      )

      r =
        leaves("never", :ask, [@server, false],
          invariants: [Laws.resources_released([:other])],
          cover: [over: Laws.covers_operation(:other)]
        )

      assert r.kind == :not_covered
    end

    test "a process that is about to end: a leftover in every state, none at the end" do
      now = [invariants: [Laws.resources_released()]]
      ended = [finally: [Laws.resources_released()]]
      reason = fails(leaves("helper", :helper, [false], now), "released/4")
      assert reason =~ "left the process #PID<spawned1>, started in step"
      passes(leaves("helper_end", :helper, [false], ended))
      passes(leaves("helper_mended", :helper, [true], now))
    end

    test "keep: names what stays on purpose" do
      kept = [finally: [Laws.resources_released([:hire], keep: {Leaves205, :kept})]]
      passes(leaves("hire_one", :hire, [1], kept))
      reason = fails(leaves("hire_two", :hire, [2], kept), "released/4")
      assert reason =~ "Fix.Leaves205.kept/1 does not return"
      assert reason =~ "#PID<spawned2>"

      fails(
        leaves("hire", :hire, [1], finally: [Laws.resources_released([:hire])]),
        "released/4"
      )
    end

    test "on the BEAM: the wrong programs leave it, the mended ones do not" do
      {:ok, server} = GenServer.start_link(Leaves205, 0)
      {:ok, slow} = GenServer.start_link(Leaves205, 1)

      # (what is in the mailbox when the server has answered everything)
      mail = fn server, fun ->
        in_process(fn ->
          fun.()
          :sys.get_state(server)
          Process.sleep(2)
          elem(Process.info(self(), :messages), 1)
        end)
      end

      left = fn n, server, fun -> Enum.count(1..n, fn _ -> mail.(server, fun) != [] end) end

      assert left.(200, server, fn -> Leaves205.ask(server, false) end) > 0
      assert left.(200, server, fn -> Leaves205.ask(server, true) end) == 0
      assert left.(300, slow, fn -> Leaves205.deadline(slow, false) end) > 0
      assert left.(300, slow, fn -> Leaves205.deadline(slow, true) end) == 0

      things = fn mended? ->
        in_process(fn ->
          :raised = Leaves205.every(server, mended?)
          {:monitors, monitors} = Process.info(self(), :monitors)
          {:links, links} = Process.info(self(), :links)
          tables = Enum.count(:ets.all(), &(:ets.info(&1, :owner) == self()))
          named = Process.whereis(:fix205_name)
          if named, do: Process.unregister(:fix205_name)
          Process.unlink(server)
          {length(monitors), server in links, tables, named != nil}
        end)
      end

      # (two monitors and one table are not made in an operation)
      assert things.(false) == {4, true, 2, true}
      assert things.(true) == {2, false, 1, false}

      # (the helper is still there in some of the runs right after the operation)
      alive = fn mended? ->
        Enum.count(1..300, fn _ ->
          in_process(fn -> Process.alive?(Leaves205.helper(mended?)) end)
        end)
      end

      assert alive.(false) > 0
      assert alive.(true) == 0
      assert in_process(fn -> Process.alive?(Leaves205.hire(1)) end)
    end
  end

  describe "no_stale_routing" do
    test "a pid kept from before goes to the old owner, a new lookup does not" do
      reason = fails(routes("cached", :leave, false, []), "routed/4")

      assert reason =~
               ~r/operation {:ask, :fix205_owner} of alice began in step \d+, when ownera was no longer the owner \(nobody was\), and went to it in step \d+: it is alive and got the message/
    end

    test "a new lookup passes, with a request of before still on its way" do
      for how <- [:leave, :kill] do
        cover = if how == :leave, do: [in_flight: {Routes205, :in_flight}], else: []
        passes(routes("lookup_#{how}", how, true, cover: cover))
      end
    end

    test "a request to an owner that is dead is lost" do
      reason = fails(routes("cached_dead", :kill, false, []), "routed/4")
      assert reason =~ "it is dead and the message is lost"
    end

    @tag :full
    test "confirmed: and operations:" do
      law = &[invariants: [Laws.no_stale_routing({Routes205, :owners}, &1)]]
      fails(routes("dropped", :drop, false, law.([])), "routed/4")
      passes(routes("dropped_replaced", :drop, false, law.(confirmed: :replaced)))

      reason =
        fails(routes("cached_replaced", :leave, false, law.(confirmed: :replaced)), "routed/4")

      assert reason =~ "(another process was)"
      passes(routes("cached_others", :leave, false, law.(operations: [:other])))
    end

    test "a function of owners that returns something else stops the check" do
      r =
        routes("no_owners", :leave, true,
          invariants: [Laws.no_stale_routing({Routes205, :no_owners})]
        )

      assert r.kind == :unsupported
      assert r.reason =~ "Fix.Routes205.no_owners/1"
    end

    test "on the BEAM: after the change the kept pid is asked, or is dead" do
      for {how, again?, second} <- [
            {:leave, false, :old},
            {:leave, true, :new},
            {:kill, false, :lost},
            {:kill, true, :new}
          ],
          _ <- 1..50 do
        {:ok, first} = GenServer.start(Routes205, :old)
        {:ok, new} = GenServer.start(Routes205, :new)
        client = Task.async(fn -> Routes205.client(again?, true) end)
        Routes205.hand_over(first, new, how, client.pid, true)
        assert {:old, ^second} = Task.await(client)
        for pid <- [first, new], do: Process.exit(pid, :kill)
        gone(:fix205_owner)
      end
    end
  end

  test "the marks: nested, after a raise, and what they return" do
    assert Operation.run(:outer, fn ->
             Operation.run(:inner, fn -> Process.get(:gla_operation) end)
           end) ==
             [:inner, :outer]

    assert catch_throw(Operation.run(:thrown, fn -> throw(:it) end)) == :it
    assert Process.get(:gla_operation) == []
  end

  test "what the laws refuse" do
    # (apply/3: Elixir 1.21 warns of a wrong argument that it can see)
    for {law, args} <- [
          resources_released: [[]],
          resources_released: [:ask],
          resources_released: [:all, [allow: [:timer]]],
          resources_released: [:all, [allowed: []]],
          resources_released: [:all, [keep: :kept]],
          no_stale_routing: [:owners],
          no_stale_routing: [{Routes205, :owners}, [confirmed: :maybe]]
        ],
        do: assert_raise(ArgumentError, fn -> apply(Laws, law, args) end)

    assert_raise ArgumentError, ~r/one function of owners/, fn ->
      routes("two", :leave, true,
        invariants: [
          Laws.no_stale_routing({Routes205, :owners}),
          Laws.no_stale_routing({Routes205, :no_owners})
        ]
      )
    end
  end

  defp in_process(fun), do: fun |> Task.async() |> Task.await()

  defp gone(name) do
    if Process.whereis(name), do: gone(name)
  end
end
