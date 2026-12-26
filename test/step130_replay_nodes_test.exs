defmodule GlaPlus.Step130ReplayNodesTest do
  @moduledoc """
  Step 130: the counterexample of a scenario with `nodes:` as a script
  that runs on real nodes. The script makes every signal between the
  nodes arrive when the trace says so, or ends with COULD NOT REPLAY; a
  trace of which this is known beforehand gets no script.

  Set `GLA_REPLAY_RUNS` to run each script more than once.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: timeout(600_000)

  @file_ "test/fixtures/replay_nodes.ex"
  @fix Fix.ReplayNodes

  # alice on the left is given bob, bob on the right is given alice; the
  # law says that `who` never ends with `value`
  defp pair(name, alice, bob, {who, value}, more \\ []) do
    Map.merge(
      %{
        name: "replay_nodes_#{name}",
        files: [@file_],
        nodes: [left: [:alice], right: [:bob]],
        keep_alive: [:alice, :bob],
        clients: [alice: {@fix, alice, [{:pid, :bob}]}, bob: {@fix, bob, [{:pid, :alice}]}],
        finally: [{@fix, :not_this, [who, value]}]
      },
      Map.new(more)
    )
  end

  defp counterexample(scenario) do
    scenario = Scenario.new(scenario)
    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)
    {r, scenario}
  end

  defp script(scenario) do
    {r, scenario} = counterexample(scenario)
    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario))
    Path.expand(path)
  end

  defp refused(scenario, reason) do
    {r, scenario} = counterexample(scenario)
    assert_raise ArgumentError, reason, fn -> Replay.script(r, scenario) end
  end

  # a cast that is lost with the link
  setup_all do
    {:ok, path: script(pair("casts", :casts_cuts, :serves, {:alice, 0}))}
  end

  describe "node stops and restarts" do
    @tag :full
    test "a connection attempted while the peer is down fails" do
      scenario = pair("while_down", :while_down, :idles, {:alice, false})
      assert reproduced(script(scenario)) =~ "alice: {:ok, false}"
    end

    @tag :full
    test "the monitor and the law see the node go down" do
      scenario =
        pair("stops", :stops, :idles, {:alice, :unused}, finally: [{@fix, :stays_up, []}])

      assert reproduced(script(scenario)) =~ "alice: {:ok, :noconnection}"
    end

    @tag :full
    test "a law cannot be asked about the pid of a future client" do
      scenario =
        pair("unborn", :stops, :idles, {:alice, :noconnection},
          restart: [right: [bob2: {@fix, :greets, [{:pid, :alice}]}]]
        )

      {out, status} = elixir(script(scenario))
      assert {status, last(out)} == {0, "OUTCOME MATCHED"}, out
      assert out =~ "bob2: :not_started"
    end

    @tag :full
    test "two successive starts take their clients in order" do
      greet = {@fix, :greets, [{:pid, :alice}]}

      scenario =
        pair("twice", :twice, :idles, {:alice, true},
          restart: [right: [bob2: greet], right: [bob3: greet]],
          keep_alive: [:alice, :bob, :bob2, :bob3]
        )

      assert reproduced(script(scenario)) =~ "bob3: {:ok, :ok}"
    end

    @tag :full
    test "the new client connects under the old node name with another pid" do
      scenario =
        pair("restarts", :restarts, :idles, {:alice, true},
          restart: [right: [bob2: {@fix, :greets, [{:pid, :alice}]}]],
          keep_alive: [:alice, :bob, :bob2]
        )

      assert reproduced(script(scenario)) =~ "bob2: {:ok, :ok}"
    end
  end

  describe "replayed" do
    @tag :full
    test "a message that is lost with the link, and the same one that arrives" do
      out = reproduced(script(pair("sends", :sends_cuts, :got_first, {:alice, :lost})))
      assert out =~ "alice: {:ok, :lost}"
      out = reproduced(script(pair("sends_got", :sends_cuts, :got_first, {:alice, :got})))
      assert out =~ "alice: {:ok, :got}"
    end

    @tag :full
    test "a worker ends and the link goes: the DOWN is lost" do
      ends = [expect_exit: [spawned1: :done]]
      reproduced(script(pair("down", :watches, :worker_cuts, {:alice, :noconnection}, ends)))
    end

    @tag :full
    test "link/1 that the other end never hears of, and unlink/1" do
      lost = {:alice, {:noconnection, :nothing}}
      reproduced(script(pair("link", :links_cuts, :hears, lost)))
      reproduced(script(pair("unlink", :unlinks_cuts, :hears, {:alice, :noconnection})))
    end

    @tag :full
    test "the exit signal of a link ends a process of the other node" do
      ends = [expect_exit: [alice: :shutdown, spawned1: :shutdown]]
      reproduced(script(pair("linked", :ends_linked, :linked_worker, {:bob, :shutdown}, ends)))
    end

    @tag :full
    test "Process.exit/2 that is lost with the link, and one that arrives" do
      ends = [expect_exit: [spawned1: :killed]]
      reproduced(script(pair("exit", :exits_cuts, :has_worker, {:alice, :lives}, ends)))
      reproduced(script(pair("killed", :exits_cuts, :has_worker, {:alice, :killed}, ends)))
    end

    @tag :full
    test "two messages to a name that is taken between them" do
      reproduced(script(pair("name", :sends_name, :takes_name, {:bob, 2})))
    end

    @tag :full
    test "a receive that leaves a nodedown before its message where it is" do
      path = script(pair("hears_first", :hears_cut_first, :idles, {:alice, :both}))
      assert File.read!(path) =~ ~s(others: ["{:nodedown, :right} is before it)
      reproduced(path)
    end

    @tag :full
    test "a server that raises, and a wait for ever" do
      path = script(Map.delete(pair("boom", :calls_boom, :serves, {:bob, nil}), :finally))
      out = reproduced(path)
      assert out =~ ~s(spawned1: {:exit, {%ArgumentError{message: "boom"}, []}})
      # (the property itself, asked of the nodes: step 131)
      assert out =~ "NoCrash is false for what the nodes have: a crash of spawned1"
      stuck = Map.delete(pair("deadlock", :asks_cuts, :answers_once, {:bob, nil}), :finally)
      out = reproduced(script(stuck))
      assert out =~ "alice: {:alive, :waiting}"
      assert out =~ "Deadlock: every process was let go, and none went on in 300 ms"
    end

    @tag :full
    test "three nodes: a message that another one overtakes" do
      path =
        script(%{
          name: "replay_nodes_three",
          files: [@file_],
          nodes: [a: [:na], b: [:nb], c: [:nc]],
          keep_alive: [:na, :nb, :nc],
          clients: [
            na: {@fix, :sends_both, [{:pid, :nb}, {:pid, :nc}]},
            nb: {@fix, :relays, [{:pid, :na}, {:pid, :nc}]},
            nc: {@fix, :hears_both, [{:pid, :na}, {:pid, :nb}]}
          ],
          finally: [{@fix, :not_this, [:nc, :relayed]}]
        })

      reproduced(path)
    end

    @tag :full
    test "a law of GlaPlus.Laws, servers that name each other, a cut that Laws adds" do
      leaders = %{
        name: "replay_nodes_leaders",
        files: ["test/fixtures/dist_laws.ex"],
        nodes: [left: [:la], right: [:lb]],
        servers: [la: {Fix.DistLaws.Leader, :least}, lb: {Fix.DistLaws.Leader, :least}],
        invariants: [
          GlaPlus.Laws.at_most_one({Fix.DistLaws, :leader?}, [left: :la, right: :lb], [])
        ]
      }

      out = leaders |> GlaPlus.Laws.partition_heals({:left, :right}) |> script() |> reproduced()
      assert out =~ "GlaPlus.Laws.Distributed.at_most_one/4 is false for what the nodes have"
    end
  end

  describe "controls" do
    test "the script as it is: the cast is lost", %{path: path} do
      assert reproduced(path) =~ "spawned1: {:alive, {:state, 0}}"
    end

    @tag :full
    test "a trace that is tampered with", %{path: path} do
      # the server's answer
      bad = change(path, "answer.exs", "value: {:reply, 0, 0}", "value: {:reply, 1, 1}")
      {out, status} = elixir(bad)
      assert status == 3 and last(out) =~ ~r/COULD NOT REPLAY: step \d+: .*not \{:reply, 1, 1\}/

      # the step that takes the link away
      [cut] = Regex.run(~r/  # 11 \[alice\] disconnect.*\n.*\n/, File.read!(path))
      {out, status} = elixir(change(path, "no_cut.exs", cut, ""))
      assert status == 3 and last(out) =~ "COULD NOT REPLAY: step 12: alice is about to do"

      # what the model ends with
      ends = "spawned1: {:alive, {:state, 0}}"
      bad = change(path, "ends.exs", ends, "spawned1: {:alive, {:state, 1}}")
      {out, status} = elixir(bad)
      assert {status, last(out)} == {1, "NOT REPRODUCED"}
    end

    # (the files of the scenario are read from the directory the script is
    # run in: here, with a change that leaves all lines where they are)
    defp changed_program(path, text, by),
      do: elixir(path, changed_program(path, @file_, text, by))

    test "a program without the fault", %{path: path} do
      {out, status} =
        changed_program(path, "GenServer.cast(server, {:add, 1})", "GenServer.call(server, :get)")

      assert status == 3 and last(out) =~ "COULD NOT REPLAY: step 10: alice is about to do call"
    end

    test "a law that is true of what the nodes have", %{path: path} do
      {out, status} =
        changed_program(
          path,
          "view.result[name] != {:ok, value}",
          "is_map(view) or {name, value}"
        )

      assert {status, last(out)} == {1, "NOT REPRODUCED"}
    end
  end

  describe "no script" do
    @tag :full
    test "an order that the connection does not have" do
      refused(
        pair("told", :watches_told, :worker_tells, {:alice, :told_first},
          expect_exit: [spawned1: :done]
        ),
        ~r/cannot replay this trace: step \d+: a receive of alice gives up.*the DOWN message/
      )
    end

    @tag :full
    test "a receive that waits a minute and gives up" do
      refused(
        pair("gives_up", :gives_up, :answers_once, {:alice, :gave_up}),
        ~r/cannot replay this trace: step \d+: a receive that waits 60000 ms gives up/
      )
    end

    test "a gen_statem with no node" do
      r = %Check{kind: :counterexample, trace: [%{n: 1, text: "", loc: nil}], states: ""}
      scenario = Scenario.new(pair("no", :asks_cuts, :answers_once, {:bob, 0}))
      scenario = %{scenario | statems: [door: {Fix.RemoteCall.Door, 0}]}

      assert_raise ArgumentError, ~r/a gen_statem must be assigned/, fn ->
        Replay.script(r, scenario)
      end
    end

    @tag :full
    test "a trace that the script finds impossible on the nodes ends it" do
      path = script(pair("hears", :hears_cut, :idles, {:alice, :told}))
      {out, status} = elixir(path)
      assert status == 3 and last(out) =~ ~r/COULD NOT REPLAY: step \d+: alice takes another/
    end
  end

  describe "the nodes of a script" do
    defp peers do
      {out, 0} = System.cmd("ps", ["-Awwo", "pid,args"])
      for line <- String.split(out, "\n"), line =~ "-gla_creation", do: line
    end

    # the nodes of the script with this OS pid, and of no other script
    # that runs on the machine
    defp peers_of(pid) do
      {out, 0} = System.cmd("ps", ["-Awwo", "pid,ppid,args"])

      rows =
        for line <- String.split(out, "\n"),
            [_, p, pp, args] <- [Regex.run(~r/^\s*(\d+)\s+(\d+)\s+(.*)$/, line)],
            do: {String.to_integer(p), String.to_integer(pp), args}

      parent = Map.new(rows, fn {p, pp, _} -> {p, pp} end)

      for {_, pp, args} <- rows,
          args =~ "-gla_creation",
          pid in [pp, parent[pp]],
          do: args
    end

    defp until(fun, n \\ 400) do
      cond do
        value = fun.() -> value
        n == 0 -> flunk("waited too long")
        true -> Process.sleep(25) && until(fun, n - 1)
      end
    end

    defp open(path) do
      exe = System.find_executable("elixir")
      port = Port.open({:spawn_executable, exe}, [:binary, :exit_status, args: [path]])
      {:os_pid, pid} = Port.info(port, :os_pid)
      {port, pid}
    end

    defp status(port) do
      receive do
        {^port, {:exit_status, status}} -> status
      after
        30_000 -> flunk("the script did not end")
      end
    end

    @tag :timing
    test "have no cookie in their arguments, and listen on this machine only", %{path: path} do
      {port, pid} = open(path)
      new = until(fn -> if length(p = peers_of(pid)) >= 2, do: p end)
      assert status(port) == 0

      for line <- new do
        refute line =~ "cookie"
        assert line =~ "inet_dist_use_interface {127,0,0,1}"
      end
    end

    @tag :full
    test "a peer lost after boot does not expose the cookie in the error", %{path: path} do
      broken =
        change(
          path,
          "lost_peer.exs",
          "    secret(s, node)\n",
          "    if node == :right, do: :peer.stop(peer)\n    secret(s, node)\n"
        )

      {out, status} = elixir(broken)
      assert status == 3 and last(out) =~ "COULD NOT REPLAY"
      assert last(out) =~ "could not set the cookie of node right"
      refute out =~ ~r/[0-9A-F]{40}/
    end

    @tag :timing
    test "end with a script that is killed, which does not say REPRODUCED", %{path: path} do
      # (it has not ended by itself when the signal comes)
      path =
        change(
          path,
          "waits.exs",
          "    verdict(c, s)\n",
          "    Process.sleep(60_000)\n    verdict(c, s)\n"
        )

      for {signal, code} <- [{"-TERM", 143}, {"-QUIT", 131}, {"-KILL", 137}] do
        {port, pid} = open(path)
        # (its own nodes: other scripts can run on the machine)
        mine = until(fn -> if length(p = peers_of(pid)) >= 2, do: p end)
        [dir | _] = Regex.run(~r/\S*gla_replay_\w+/, hd(mine))
        # (nothing can be tidied up after a KILL)
        on_exit(fn -> File.rm_rf!(dir) end)

        {_, 0} = System.cmd("kill", [signal, "#{pid}"])
        assert status(port) == code
        until(fn -> not Enum.any?(peers(), fn line -> Enum.any?(mine, &(line =~ &1)) end) end)
      end
    end

    # OTP's own handler ends a program with status 0. It must be out of
    # the way before the script compiles its modules, which takes a second.
    test "are not started by a script that is killed at its first lines", %{path: path} do
      path = change(path, "first.exs", "\nfor dir <- ", "\nIO.puts(\"first\")\nfor dir <- ")

      for _ <- 1..5 do
        {port, pid} = open(path)
        assert_receive {^port, {:data, "first" <> _}}, 30_000
        {_, 0} = System.cmd("kill", ["-TERM", "#{pid}"])
        assert status(port) == 143
      end
    end

    # The ports between the nodes are open to every program of the machine.
    # These come before the nodes have connected, and stay.
    test "are not disturbed by a stranger at the ports of the script", %{path: path} do
      {port, pid} = open(path)
      new = until(fn -> if length(p = peers_of(pid)) >= 2, do: p end)

      strangers =
        for line <- new,
            [_, to] <- Regex.scan(~r/-gla_ports \S+ (\d+)/, line),
            sent <- [
              # the last frame of a handshake, and a packet that is none
              <<1::16, "r", 5::32, 112, 131, 255, 0, 1>>,
              <<1::16, "r", 0xFFFFFFFF::32, "x">>,
              <<0::16, 0::16>>,
              <<0xFFFF::16, "N">>,
              <<>>
            ] do
          {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, String.to_integer(to), [:binary])
          # (a node that has not said yet where it listens has no
          # connections: the script closes this one at once, and the
          # bytes may find it closed)
          assert :gen_tcp.send(socket, sent) in [:ok, {:error, :closed}, {:error, :einval}]
          socket
        end

      assert length(strangers) == 10
      assert status(port) == 0
    end

    @tag :full
    test "an edit to the runtime is executed even after a replay", %{path: path} do
      assert {_, 0} = elixir(path)
      changed = change(path, "runtime.exs", "def run(c) do", "def run(c) do\n    System.halt(77)")
      assert {_, 77} = elixir(changed)
    end

    test "are its own: two scripts at once", %{path: path} do
      tasks = for _ <- 1..2, do: Task.async(fn -> elixir(path) end)
      for {out, status} <- Task.await_many(tasks, 120_000), do: assert(status == 0, out)
    end
  end

  # Elixir 1.19 can rewrite Process.send_after/3 to the Erlang BIF,
  # whose first argument is the delay.
  @clock_stubs %{
    {System, :system_time, 1} => {@fix, :clock},
    {Process, :send_after, 3} => {@fix, :timer},
    {:erlang, :send_after, 3} => {@fix, :erlang_timer}
  }

  describe "clock and timer stubs" do
    @tag :full
    test "the stub sends a clock reading over the real connection" do
      scenario =
        pair("clock", :clocked, :reads_time, {:bob, 42}, stubs: @clock_stubs)

      out = reproduced(script(scenario))
      assert out =~ "Replaying with clock and timer stubs"
      assert out =~ "bob: {:ok, 42}"
    end

    test "other replacements are still refused" do
      scenario =
        pair("other_stub", :idles, :idles, {:alice, :ok},
          stubs: %{{:erlang, :phash2, 1} => {@fix, :clock}}
        )

      refused(scenario, ~r/only clock and timer stubs/)
    end
  end

  # For each thing the script can do: the counterexample against a
  # program without the fault, and a trace that is tampered with. Neither
  # may end with REPRODUCED or OUTCOME MATCHED.
  describe "controls: nodes that stop and start, a dial, stubs" do
    @greets [restart: [right: [bob2: {@fix, :greets, [{:pid, :alice}]}]]]

    @tag :full
    test "a node that starts again" do
      path =
        script(
          pair(
            "restarts_c",
            :restarts,
            :idles,
            {:alice, true},
            [keep_alive: [:alice, :bob, :bob2]] ++ @greets
          )
        )

      # the program: the new process is taken for the old one
      dir =
        changed_program(
          path,
          @file_,
          "({:hello, pid} -> pid != bob)",
          "({:hello, pid} -> pid == bob)"
        )

      could_not(path, ~r/alice, ret: false, not true/, dir)
      # the model's end
      not_reproduced(change(path, "ends.exs", "bob2: {:ok, :ok}", "bob2: {:ok, :no}"))
      # a trace in which the node never starts again
      bad = drop(path, "no_start.exs", ~r/the node :right starts again/)
      could_not(bad, ~r/bob2 has not been started/)
    end

    @tag :full
    test "a dial while the other node is down" do
      path = script(pair("while_down_c", :while_down, :idles, {:alice, false}))
      text = "    Node.connect(node(bob))\n  end\n\n  def restarts"
      dir = changed_program(path, @file_, text, String.replace(text, "node(bob)", "node()"))
      could_not(path, ~r/alice, ret: true, not false/, dir)
      not_reproduced(change(path, "ends.exs", "alice: {:ok, false}", "alice: {:ok, true}"))
      # the node is never stopped: the dial does not fail
      bad = drop(path, "no_stop.exs", ~r/the node :right stops/)
      could_not(bad, ~r//)
    end

    @tag :full
    test "a stub of the clock" do
      path =
        script(pair("clock_c", :clocked, :reads_time, {:bob, 42}, stubs: @clock_stubs))

      dir =
        changed_program(
          path,
          @file_,
          "def clock(:millisecond), do: 42",
          "def clock(:millisecond), do: 43"
        )

      could_not(path, ~r/\{:time, 43\}, not \{:time, 42\}/, dir)
      not_reproduced(change(path, "ends.exs", "bob: {:ok, 42}", "bob: {:ok, 41}"))
    end
  end

  describe "a node that starts again" do
    @controls "test/fixtures/replay_controls.ex"
    @c Fix.ReplayControls

    defp again(name, alice, law, more) do
      pair(
        name,
        alice,
        :idle,
        {:alice, true},
        [
          files: [@controls],
          clients: [alice: {@c, alice, [{:pid, :bob}]}, bob: {@c, :idle, [{:pid, :alice}]}],
          finally: [law],
          keep_alive: [:alice, :bob, :bob2]
        ] ++
          more
      )
    end

    @tag :full
    test "has the names of registered: for its new processes" do
      scenario =
        again("asks_name", :asks_name, {@c, :not_this, [:alice, true]},
          restart: [right: [bob2: {@c, :answers, [{:pid, :alice}]}]],
          registered: [:bob2]
        )

      path = script(scenario)
      assert reproduced(path) =~ "bob2: {:ok, :ok}"
      # (the message to the name is what the answer depends on)
      bad = drop(path, "lost.exs", ~r/\[bob2\] .*receives it|\[bob2\] receives a mail signal/)
      could_not(bad, ~r/the mailbox of bob2 is \[\]/)
    end

    @tag :full
    test "drops a message to a process of its earlier start" do
      scenario =
        again("stale", :stale, {@c, :not_this, [:bob2, :fresh]},
          restart: [right: [bob2: {@c, :greets, [{:pid, :alice}]}]]
        )

      path = script(scenario)
      out = reproduced(path)
      assert out =~ "bob2: {:ok, :fresh}"
      assert out =~ "alice: {:ok, :noproc}"
      not_reproduced(change(path, "ends.exs", "bob2: {:ok, :fresh}", "bob2: {:ok, :stale}"))
    end
  end

  describe "no script: the scenario" do
    defp fake(more) do
      r = %Check{kind: :counterexample, trace: [%{n: 1, text: "", loc: nil}], states: ""}
      scenario = Scenario.new(pair("no", :asks_cuts, :answers_once, {:bob, 0}))
      {r, Map.merge(scenario, Map.new(more))}
    end

    # Shared meshes are exercised in step156_global_replay_test.exs.
    test "connect_all requires a complete three-node mesh" do
      assert_raise ArgumentError,
                   ~r/connect_all: true requires three initially linked nodes/,
                   fn ->
                     Scenario.new(
                       pair("no", :asks_cuts, :answers_once, {:bob, 0}, connect_all: true)
                     )
                   end
    end

    test "a stub that is in no module of the scenario" do
      {r, scenario} = fake(stubs: %{{System, :system_time, 1} => {String, :length}})

      assert_raise ArgumentError,
                   ~r/the stub String.length\/1 must be exported by a module of the scenario's files: or modules:/,
                   fn ->
                     Replay.script(r, scenario)
                   end

      {r, scenario} = fake(stubs: %{{System, :system_time, 1} => {@fix, :no_such}})

      assert_raise ArgumentError, ~r/the stub Fix.ReplayNodes.no_such\/1 must be exported/, fn ->
        Replay.script(r, scenario)
      end
    end

    test "a stop inside one node, in plain words" do
      refused(
        pair("local_stop", :local_stop, :idle, {:alice, :ok},
          files: [@controls],
          clients: [alice: {@c, :local_stop, [{:pid, :bob}]}, bob: {@c, :idle, [{:pid, :alice}]}],
          finally: [{@c, :not_this, [:alice, :ok]}],
          bounds: %{max_spawns: 2}
        ),
        ~r/cannot replay this trace: step \d+: .*a stop of a process of the caller's own node \(GenServer.stop, Supervisor.stop, :sys.terminate\) is not replayed on several nodes/
      )
    end
  end

  @tag :full
  test "a typed nodedown and the visible nodes after the cut" do
    scenario = pair("visible", :visible, :idles, {:alice, [:left]})
    assert reproduced(script(scenario)) =~ "alice: {:ok, [:left]}"
  end
end
