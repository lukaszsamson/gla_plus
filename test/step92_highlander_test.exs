defmodule GlaPlus.Step92HighlanderTest do
  @moduledoc """
  Highlander (github.com/derekkraan/highlander at e35ad71, mix.exs 0.2.1,
  lib/highlander.ex, unmodified) on two nodes, one Highlander on each.

  A Highlander registers itself as `{Highlander, id}` with `:global`. The
  one that gets the name starts a supervisor with the child; the other
  monitors the name's owner and tries again at its `DOWN`. For a name
  conflict after a partition it gives `:global` a resolver that sends one
  of the two Highlanders an exit `:name_conflict`; that one stops its
  supervisor and ends with `{:shutdown, :name_conflict}`.

  Nothing of Highlander is replaced by a stub. The child is the
  fixture's (test/fixtures/highlander.ex): it answers `:who` with its
  node. "Named" means that the child has the global name `:hl_child`,
  which is how a caller on any node finds it (Highlander has no lookup).

  What is checked and found:

  1. Connected, both started at any time. Never two Highlanders with a
     child, never two children, at the end one of each; a client on each
     node that asks the named child gets the same node. Holds.

  2. The owner goes.
     * Stopped (`terminate/2` stops the child first): the other one takes
       over, and the two children are never alive together. Holds with
       both Highlanders on one node. With one on each node the check
       does not end (see "limits" below).
     * Killed: the other one starts its child while the first child is
       still there (the dead Highlander's supervisor has not ended it
       yet). Two children at once; one at the end. Real: on two nodes,
       with a child that takes 300 ms to end, two children are seen.
     * Killed, and the child is named: the new child cannot have the
       name, `Supervisor.start_link/2` gives `{:error, {:shutdown,
       {:failed_to_start_child, :one, {:already_started, pid}}}}`, and
       the Highlander ends with a `MatchError` at lib/highlander.ex:59
       (`{:ok, pid} = Supervisor.start_link(...)`). Real: on two nodes
       with the slow child every Highlander that tries crashes until the
       supervisors above them give up, and no child is left on either
       node.
     * The child is killed: its supervisor starts it again on the same
       node, the other Highlander does nothing. Holds.

  3. A partition and a heal.
     * Two children during the partition (expected), and they stay
       until `:global` has resolved the name.
     * Child without a name: a conflict stops one Highlander's child.
       When registration itself reconnects the nodes there need be no
       conflict. Both children can survive, also on two real nodes.
     * Named child: one run ends with no child at all. `:global`
       resolves two names. For `:hl_child` its own resolver kills the
       child of the larger node (global.erl, `random_exit_name/3`). For
       Highlander's name Highlander's resolver stops the Highlander of
       the node that runs it, which is the smaller node (global.erl,
       `exchange_names/4`: "the resolve function is called from the
       smaller node", with the local pid as the last argument, and
       lib/highlander.ex:50 exits that one). So each node loses its
       child. The surviving Highlander's supervisor starts the child
       again, and as long as the other node's child still has the name
       (it is being stopped) that fails with `already_started`; after
       the third failed restart the supervisor gives up with
       `:shutdown`. Highlander traps exits and has a `handle_info/2`
       clause for `{:EXIT, _, :name_conflict}` only (lib/highlander.ex:33):
       `{:EXIT, supervisor, :shutdown}` is a `FunctionClauseError`, and
       `terminate/2` then exits with `noproc` for the supervisor that is
       gone. Both Highlanders are gone and nobody answers.
       Real: seen on two nodes with `name: {:global, :hl_child}` in 2 of
       10 runs with a child that ends at once, and in every run with a
       child that takes 300 ms to end. What happens next depends on the
       supervisor above: a Highlander that is `:temporary` stays away (no
       child in the cluster); the default, `:permanent`, is started
       again and crashes again as long as the name is taken, which can
       take that supervisor down too.

  Stubs: none for Highlander. For the named child of 3,
  `Fix.HlChild.claim/1` (the child's own registration) is replaced by
  `Fix.HlStub.claim/1`, which waits for `:global.sync/0` first.

  Limits of the model that this met (lib/ is as it was):

  * (Mended with this step.) A name of a process that was gone could
    stay with the model's name server past a later registration. On a
    node the `DOWN` is in the name server's mailbox before a request
    made after it (register_name/3 goes through
    `gen_server:call(global_name_server, {registrar, Fun})`). It made
    "the owner is stopped, the child is named" a counterexample that a
    node does not show, and "the owner is stopped" endless. A
    registration now waits until the name server of its node has
    dropped the names of processes that have ended.
  * (Mended with this step.) After a reconnection a registration could
    come in between the resolutions of two names. Once the name servers
    hold the lock the registration waits. It can still go first before
    they take the lock (step 155). The stub above was kept.
  * `:erlang.monotonic_time/1` in `:supervisor.add_restart/1`
    (supervisor.erl:2196) is unsupported without `clock:`.
  * A stub cannot call the function it replaces ("recursive call") or
    the model's module ("call to GlaPlus.Models.Global.register_name/3").
  * A property with `for`, `Enum.at/2` and `Enum.drop/2` made a module
    of 1.9 MB with which TLC did not get to its initial state in 300 s;
    the same with plain recursion is checked in seconds.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Highlander, Fix.HlRun, Fix.HlProps]}

  @client Fix.HlClient
  @props Fix.HlProps
  @one {Fix.HlProps, :one_child_at_the_end}
  @never_both {Fix.HlProps, :never_both_children}
  @claim %{{Fix.HlChild, :claim, 1} => {Fix.HlStub, :claim}}

  setup_all do
    {:ok, ebin: Upstream.ebin(:highlander)}
  end

  defp spec(named), do: %{id: :one, start: {Fix.HlChild, :start_link, [named]}}

  defp run(name, ebin, scenario) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "highlander_#{name}",
            files: ["test/fixtures/highlander.ex"],
            ebin: [ebin],
            modules: [Highlander],
            workers: 4
          },
          Map.new(scenario)
        )
      )

    if System.get_env("GLA_STEP92_PRINT"),
      do:
        IO.puts(
          "\n== #{name}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}\n#{inspect(r.stats)}"
        )

    r
  end

  # Two Highlanders that a client on each node starts, in a fixed order
  # (Fix.HlClient). The processes of a run are then spawned1 and
  # spawned4 (the Highlanders), spawned2 and spawned5 (supervisors),
  # spawned3 and spawned6 (children).
  defp pair(name, ebin, named, {lf, largs}, rf, opts) do
    run(
      name,
      ebin,
      [
        clients: [
          lcli: {@client, lf, [spec(named), {:pid, :rcli} | largs]},
          rcli: {@client, rf, [spec(named), {:pid, :lcli}]}
        ],
        nodes: [left: [:lcli], right: [:rcli]],
        observe: {@props, :alive},
        bounds: %{max_spawns: 9, max_int: 10_000}
      ] ++ opts
    )
  end

  defp solo(name, ebin, how, opts) do
    run(
      name,
      ebin,
      [
        clients: [lcli: {@client, :solo, [spec(false), how]}],
        observe: {@props, :alive},
        bounds: %{max_spawns: 6}
      ] ++ opts
    )
  end

  # the steps of a trace in which a process ends
  defp ends(r, proc), do: Enum.filter(r.trace, &(&1.proc == proc and &1.text =~ "EXITS"))

  describe "connected, both started at any time" do
    defp both(name, ebin, named, opts) do
      run(
        name,
        ebin,
        [
          servers: [lhl: {Highlander, spec(named)}, rhl: {Highlander, spec(named)}],
          bounds: %{max_spawns: 4}
        ] ++ opts
      )
    end

    test "never two owners, never two children, one of each at the end", %{ebin: ebin} do
      r =
        both("connected", ebin, false,
          nodes: [left: [:lhl], right: [:rhl]],
          lifecycle: true,
          invariants: [{@props, :at_most_one_owner}, {@props, :at_most_one_child}],
          finally: [{@props, :exactly_one_owner}, {@props, :one_child}],
          observe: {@props, :owners}
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert Enum.sort(r.terminals) == [{false, true}, {true, false}]
    end

    test "a client on each node asks the named child: the same answer", %{ebin: ebin} do
      r =
        both("connected_ask", ebin, true,
          clients: [lcli: {@client, :ask, []}, rcli: {@client, :ask, []}],
          nodes: [left: [:lhl, :lcli], right: [:rhl, :rcli]],
          invariants: [{@props, :at_most_one_owner}],
          finally: [{@props, :exactly_one_owner}, {@props, :same_answer}],
          observe: {@props, :answers}
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)

      assert Enum.sort(r.terminals) == [
               {{false, true}, {:ok, :right}, {:ok, :right}},
               {{true, false}, {:ok, :left}, {:ok, :left}}
             ]
    end
  end

  describe "the owner goes, both Highlanders on one node" do
    test "stopped: the other takes over, the children never together", %{ebin: ebin} do
      r = solo("solo_stop", ebin, :stop, invariants: [@never_both], finally: [@one])

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      # the first Highlander, its supervisor and child are gone; the second's are there
      assert r.terminals == [[false, false, false, true, true, true]]
    end

    test "killed: the other takes over, one child at the end", %{ebin: ebin} do
      r =
        solo("solo_kill", ebin, :kill,
          finally: [@one],
          expect_exit: [spawned1: :killed, spawned2: :killed]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [[false, false, false, true, true, true]]
    end

    test "killed: for a while there are two children", %{ebin: ebin} do
      r =
        solo("solo_kill_two", ebin, :kill,
          invariants: [@never_both],
          expect_exit: [spawned1: :killed, spawned2: :killed]
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.HlProps.never_both_children/1"
      # the first child has not ended when the second is started
      assert ends(r, "spawned3") == []
    end
  end

  describe "the owner goes, one Highlander on each node" do
    test "stopped: the other takes over", %{ebin: ebin} do
      r =
        pair("stop", ebin, false, {:owner, [:stop]}, :watcher,
          invariants: [@never_both],
          finally: [@one],
          timeout: 120
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    test "killed, a named child: the Highlander that takes over crashes", %{ebin: ebin} do
      r =
        pair("kill_named", ebin, :option, {:owner, [:kill]}, :watcher,
          expect_exit: [spawned1: :killed, spawned2: :killed]
        )

      assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)

      assert Check.format(r) =~
               "{:badmatch, {:error, {:shutdown, {:failed_to_start_child, :one, {:already_started"

      assert ends(r, "spawned4") != []
      # the first child is alive when the second cannot have its name
      assert ends(r, "spawned3") == []
    end

    # (the first child has ended before its Highlander, and the name
    # server hears of them in that order: as two real nodes do, below)
    test "stopped, a named child: the other takes over", %{ebin: ebin} do
      r = pair("stop_named", ebin, :option, {:owner, [:stop]}, :watcher, [])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    test "the child is killed: started again on the same node", %{ebin: ebin} do
      r =
        pair("kill_child", ebin, true, {:owner, [:kill_child]}, :watcher,
          stubs: @claim,
          clock: :quiet,
          expect_exit: [spawned3: :killed]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      # left Highlander, supervisor, the child that was killed, the right
      # Highlander (it watches), the new child
      assert r.terminals == [[true, true, false, true, true]]
    end
  end

  test "a third node disconnecting from the owner can start a second child", %{ebin: ebin} do
    r =
      run("third_cut", ebin,
        clients: [
          lcli: {@client, :start_owner, [spec(false), {:pid, :rcli}]},
          rcli: {@client, :watcher, [spec(false), {:pid, :third}]},
          third: {@client, :disconnect_owner, [{:pid, :lcli}]}
        ],
        nodes: [left: [:lcli], right: [:rcli], third: [:third]],
        connect_all: true,
        # A lost connection can abort one exchange while its resolver
        # is still alive. Another pair can then start a second resolver
        # before the watcher finishes starting its child.
        bounds: %{max_spawns: 8},
        # Identify resolver starts by parent, wherever they occur.
        lifecycle: true,
        # Check the shape of the failure at the very same end. Any
        # other violation of @one trips the first law instead. Asking
        # for all ends with observe: would start a second, full search.
        finally: [{@props, :one_child_or_both_trees}, @one]
      )

    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "Fix.HlProps.one_child_at_the_end/1", Check.format(r)
  end

  # The same on three real nodes that share their names: the cut by the
  # third node ends the other connections as well, the watcher starts its
  # child and the owner keeps its own. In the model that is the end with
  # all six processes alive.
  test "real nodes: a third node disconnecting from the owner leaves two children", %{
    ebin: ebin
  } do
    true = Code.prepend_path(ebin)
    dir = Path.join(System.tmp_dir!(), "gla_hl_three_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)

    :ok =
      GlaPlus.ThreeNodes.compile(dir, [
        "test/fixtures/highlander.ex",
        "test/fixtures/highlander_run.ex"
      ])

    seen =
      for _ <- 1..3 do
        GlaPlus.ThreeNodes.run(dir, Fix.HlThree, [:owner, :watcher, :cutter], connect_all: true)
      end

    # the owner has its child in every run; the watcher has one too
    # when its connection to the owner went
    for run <- seen do
      assert {{:ok, {true, left}}, {:ok, {second, _}}, {:ok, _}} = run
      assert second == (left == [] or :b not in left)
    end

    assert {{:ok, {true, []}}, {:ok, {true, []}}, {:ok, []}} in seen
  end

  test "a resolver can start before the second supervisor" do
    GlaPlus.Loader.compile_file("test/fixtures/highlander.ex")

    # The first tree is gone. The sixth process is the new supervisor,
    # whose life says nothing about whether its child is still alive.
    history = [
      {:start, :left, :lcli},
      {:start, :lsup, :left},
      {:start, :first, :lsup},
      {:start, :right, :rcli},
      {:start, :resolver, :global_name_server},
      {:exit, :resolver, :normal},
      {:start, :rsup, :right},
      {:start, :second, :rsup}
    ]

    started = [left: false, lsup: false, first: false, right: true, resolver: false, rsup: true]
    view = %{history: history, started: started ++ [second: true]}
    assert @props.one_child_at_the_end(view)
    assert @props.never_both_children(view)
    both = %{view | started: Keyword.replace!(view.started, :first, true)}
    refute @props.never_both_children(both)
    refute @props.one_child_at_the_end(both)

    neither = %{view | started: started ++ [second: false]}
    refute @props.one_child_at_the_end(neither)
    refute @props.one_child_or_both_trees(neither)

    assert @props.never_both_children(%{
             neither
             | started: Keyword.replace!(neither.started, :first, true)
           })
  end

  describe "a partition and a heal" do
    test "no name: both children can survive the heal", %{ebin: ebin} do
      parted = fn name, opts ->
        pair(
          name,
          ebin,
          false,
          {:part_left, []},
          :part_right,
          [expect_exit: [spawned1: {:shutdown, :name_conflict}]] ++ opts
        )
      end

      r = parted.("part_two", invariants: [@never_both])
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.HlProps.never_both_children/1"

      r = parted.("part", finally: [@one])
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.HlProps.one_child_at_the_end/1"

      # (no end where the right Highlander is refused the name: 15 of 15 runs on real nodes got :yes)
      # the right Highlander got the name, and after the heal
      # the left tree is gone (the last one is the resolver's process).
      # Or, as on two real nodes below: the right node's name server still lists
      # the left node when the right Highlander registers (`Node.list/0`
      # is empty before the nodedown reaches the name server). The
      # registration connects to the left node again and replaces the
      # name there (global.erl, ins_name): no conflict, both keep their
      # child.
      assert Enum.sort(r.terminals) == [
               [false, false, false, true, true, true, false],
               [true, true, true, true, true, true]
             ]
    end

    defp slow_nodedown(ebin, left, right) do
      true = Code.prepend_path(ebin)
      dir = Path.join(System.tmp_dir!(), "gla_hl_two_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(dir) end)

      :ok =
        GlaPlus.TwoNodes.compile(dir, [
          "test/fixtures/highlander.ex",
          "test/fixtures/highlander_run.ex",
          "test/fixtures/late_nodedown.ex"
        ])

      for _ <- 1..3, do: GlaPlus.TwoNodes.run(dir, Fix.HlTwo, left, right)
    end

    test "real nodes: registration itself can reconnect and leave both children", %{ebin: ebin} do
      assert {{:ok, {1, :right}}, {:ok, {{1, :right}, true}}} in slow_nodedown(
               ebin,
               :left,
               :right
             )
    end

    test "real nodes: after sync the named child can fail to start", %{ebin: ebin} do
      assert {{:ok, :ok}, {:ok, {:already_started, :left, true}}} in slow_nodedown(
               ebin,
               :named_left,
               :named_right
             )
    end

    defp named_heal(name, ebin, funs, opts) do
      {lf, rf} = funs

      pair(
        name,
        ebin,
        true,
        {lf, []},
        rf,
        [
          stubs: @claim,
          clock: :quiet,
          # the crashes are what is looked for: the end is what counts
          allow_crash: true,
          bounds: %{max_spawns: 12, max_int: 10_000}
        ] ++ opts
      )
    end

    test "a named child: a run ends with no child and no Highlander", %{ebin: ebin} do
      r = named_heal("part_named", ebin, {:part_left, :part_right}, finally: [@one])

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.HlProps.one_child_at_the_end/1"

      text = Check.format(r)
      # the right child is killed by the resolver of its name, the left
      # Highlander is told to go
      assert Enum.any?(ends(r, "spawned6"), &(&1.text =~ ":killed"))
      # (which of the runs with that end TLC reports is not fixed)
      assert text =~ ~r/exit(_signal)?\(#PID<spawned1>, :name_conflict/
      # the restarts fail, the supervisor gives up, Highlander has no clause
      assert text =~ "{:stop, {:already_started, #PID<spawned3>}}"

      assert text =~
               "handle_info({:EXIT, #PID<spawned5>, :shutdown}), EXITS with {:function_clause"

      assert Enum.any?(r.terminals, fn alive -> not Enum.any?(alive) end)
    end

    @tag :slow
    test "a named child: each side asks when all is quiet", %{ebin: ebin} do
      r =
        named_heal("part_named_ask", ebin, {:part_left_ask, :part_right_ask},
          observe: {@props, :alive_and_told},
          timeout: 600
        )

      # Registration can reconnect the nodes before the right child
      # starts. Its name is taken. The right client matches the failed
      # start against {:ok, _} and never sends :healed to the left one.
      assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
      assert Enum.any?(ends(r, "rcli"), &(&1.text =~ ":badmatch"))

      assert Check.format(r) =~
               "{:failed_to_start_child, :one, {:already_started, #PID<spawned3>}}"

      told =
        r.terminals |> Enum.map(fn {_alive, l, r} -> {l, r} end) |> Enum.uniq() |> Enum.sort()

      # both are told the same; in the run without a child, nobody answers
      # (not {:left, :left}: the right Highlander is never refused the name, 15 of 15 runs on real nodes)
      assert told == [
               {{:ok, :nobody}, {:ok, :nobody}},
               {{:ok, :right}, {:ok, :right}}
             ]

      for {alive, {:ok, answer}, _} <- r.terminals,
          do: assert(answer == :nobody == not Enum.any?(alive))
    end
  end

  describe "on two real nodes" do
    setup %{ebin: ebin} do
      dir = Path.join(System.tmp_dir!(), "gla_highlander_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      Code.put_compiler_option(:ignore_module_conflict, true)

      for file <- ["test/fixtures/highlander.ex", "test/fixtures/highlander_run.ex"],
          {mod, bin} <- Code.compile_file(file),
          do: File.write!(Path.join(dir, "#{mod}.beam"), bin)

      on_exit(fn -> File.rm_rf!(dir) end)
      {:ok, dir: dir, ebin: ebin}
    end

    # Two connected nodes with a supervisor and `{Highlander, child}` on
    # each (the left one first: it has the child). `fun` gets the two
    # peers and the right node's name.
    defp cluster(dir, ebin, child, fun) do
      {named, restart, slow} = child
      paths = Enum.flat_map([dir, ebin | :code.get_path()], &[~c"-pa", to_charlist(&1)])
      id = System.unique_integer([:positive])

      started =
        for side <- [:a_left, :b_right] do
          {:ok, peer, node} =
            GlaPlus.NodeRestarts.start_peer(%{
              name: :"gla_hl_#{side}#{id}",
              host: ~c"127.0.0.1",
              longnames: true,
              args: paths
            })

          {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
          {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:logger])
          :ok = :peer.call(peer, Logger, :configure, [[level: :none]])
          {peer, node}
        end

      [{pl, _nl}, {pr, nr}] = started

      try do
        connect(pl, pr, nr)
        :ok = on(pl, :start, [named, restart, slow])
        :ok = on(pr, :start, [named, restart, slow])
        assert {count(pl), count(pr)} == {1, 0}
        fun.(pl, pr, nr)
      after
        for {peer, _} <- started do
          try do
            :peer.stop(peer)
          catch
            _, _ -> :ok
          end
        end
      end
    end

    defp on(peer, fun, args \\ []), do: :peer.call(peer, Fix.HlRun, fun, args)
    defp count(peer), do: length(on(peer, :children))

    defp connect(pl, pr, nr) do
      true = :peer.call(pl, Node, :connect, [nr])
      :ok = :peer.call(pl, :global, :sync, [])
      :ok = :peer.call(pr, :global, :sync, [])
    end

    defp wait_until(fun, tries \\ 200) do
      cond do
        fun.() -> :ok
        tries == 0 -> flunk("the nodes did not get there")
        true -> Process.sleep(25) && wait_until(fun, tries - 1)
      end
    end

    # the largest number of children seen at once during the next second
    defp most(pl, pr) do
      Enum.max(
        for _ <- 1..40 do
          Process.sleep(25)
          count(pl) + count(pr)
        end
      )
    end

    # parted until each side has a child, then together again
    defp part_and_heal(pl, pr, nr) do
      true = :peer.call(pl, Node, :disconnect, [nr])
      wait_until(fn -> {count(pl), count(pr)} == {1, 1} end)
      connect(pl, pr, nr)
      Process.sleep(1_500)
    end

    test "a partition and a heal, no name: one child", %{dir: dir, ebin: ebin} do
      cluster(dir, ebin, {false, :permanent, 0}, fn pl, pr, nr ->
        part_and_heal(pl, pr, nr)
        assert count(pl) + count(pr) == 1
        assert {on(pl, :top_exit), on(pr, :top_exit)} == {:none, :none}
      end)
    end

    # the child takes 300 ms to end, so that the restarts on the other
    # node always come while it still has the name
    test "a partition and a heal, a named child: no child is left", %{dir: dir, ebin: ebin} do
      cluster(dir, ebin, {:option, :temporary, 300}, fn pl, pr, nr ->
        part_and_heal(pl, pr, nr)
        assert {count(pl), count(pr)} == {0, 0}
        assert {on(pl, :highlander), on(pr, :highlander)} == {nil, nil}
        assert {on(pl, :ask), on(pr, :ask)} == {:undefined, :undefined}
      end)
    end

    # With the default restart the Highlander that crashed is started
    # again. It crashes again while the name is taken, so its supervisor
    # can give up; if not, there is one child again.
    test "the same with a permanent Highlander: it crashes", %{dir: dir, ebin: ebin} do
      cluster(dir, ebin, {:option, :permanent, 300}, fn pl, pr, nr ->
        true = :peer.call(pl, Node, :disconnect, [nr])
        wait_until(fn -> {count(pl), count(pr)} == {1, 1} end)
        before = on(pr, :highlander)
        connect(pl, pr, nr)
        Process.sleep(1_500)

        # the right Highlander kept the name and is not the process it was
        assert on(pr, :highlander) != before
        assert count(pl) + count(pr) <= 1
        if on(pr, :top_exit) == :none, do: assert(count(pl) + count(pr) == 1)
      end)
    end

    test "the owner is killed: two children at once", %{dir: dir, ebin: ebin} do
      cluster(dir, ebin, {false, :permanent, 300}, fn pl, pr, _nr ->
        on(pl, :kill_highlander)
        assert most(pl, pr) == 2
        Process.sleep(500)
        assert count(pl) + count(pr) == 1
      end)
    end

    test "the owner is killed, a named child: no child is left", %{dir: dir, ebin: ebin} do
      cluster(dir, ebin, {:option, :permanent, 300}, fn pl, pr, _nr ->
        on(pl, :kill_highlander)
        assert most(pl, pr) == 1
        Process.sleep(500)
        assert {count(pl), count(pr)} == {0, 0}
        # both supervisors above the Highlanders gave up
        assert on(pl, :top_exit) != :none and on(pr, :top_exit) != :none
      end)
    end

    test "the owner is stopped, a named child: the other takes over", %{dir: dir, ebin: ebin} do
      cluster(dir, ebin, {:option, :permanent, 300}, fn pl, pr, nr ->
        :ok = on(pl, :stop_highlander)
        wait_until(fn -> {count(pl), count(pr)} == {0, 1} end)
        assert on(pr, :top_exit) == :none
        assert {on(pl, :ask), on(pr, :ask)} == {nr, nr}
      end)
    end
  end
end
