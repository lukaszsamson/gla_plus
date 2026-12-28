defmodule GlaPlus.DiffTest do
  use ExUnit.Case, async: false

  alias Mix.Tasks.Gla.Diff

  @moduletag :tmp_dir
  @moduletag timeout: 120_000

  # CaptureIO's StringIO cannot handle the peer VM's io:setopts at boot.
  setup do
    shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(shell) end)
  end

  defp scenario(dir, map) do
    path = Path.join(dir, "scenario.exs")
    File.write!(path, inspect(Map.put(map, :name, "diff_client")))
    path
  end

  test "reject a random search and bad limits", %{tmp_dir: dir} do
    assert catch_exit(Diff.run(["example.exs", "--trials", "0"])) == {:shutdown, 3}
    assert_received {:mix_shell, :error, [usage]}
    assert usage =~ "usage: mix gla.diff"

    path = scenario(dir, %{clients: [alice: {Fix.Client, :run, []}], search: {:random, runs: 1}})
    assert catch_exit(Diff.run([path])) == {:shutdown, 2}
    assert_received {:mix_shell, :error, [out]}
    assert out =~ "requires search: :exhaustive"
  end

  test "exits require opt-in and clients that finish", %{tmp_dir: dir} do
    s = %{clients: [alice: {Fix.Client, :run, []}], expect_exit: [alice: :normal]}
    assert catch_exit(Diff.run([scenario(dir, s)])) == {:shutdown, 2}
    assert_received {:mix_shell, :error, [out]}
    assert out =~ "--exits"

    path = scenario(dir, Map.put(s, :keep_alive, [:alice]))
    assert catch_exit(Diff.run([path, "--exits"])) == {:shutdown, 2}
    assert_received {:mix_shell, :error, [out]}
    assert out =~ "keep_alive"
  end

  test "a trial cannot compare a reference in the exit reason or a stacktrace" do
    for {reason, problem} <- [
          {%{nested: [1 | make_ref()]}, "reference"},
          {{:oops, []}, "stacktrace"}
        ] do
      s = GlaPlus.Scenario.new(%{name: "diff", clients: [alice: {:erlang, :exit, [reason]}]})
      assert {:incomplete, why} = GlaPlus.Diff.trial(s, [], 1, :exits)
      assert why =~ problem
    end
  end

  @tag :full
  @tag :tlc
  test "a returned exit tuple and a real exit are distinct, including the reason", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "exit.ex"), """
    defmodule Fix.DiffExit do
      def returns, do: {:exit, :normal}
      def exits, do: exit(:normal)
    end
    """)

    path =
      scenario(dir, %{
        files: ["exit.ex"],
        clients: [alice: {Fix.DiffExit, :returns, []}, bob: {Fix.DiffExit, :exits, []}],
        expect_exit: [bob: :normal, bob: :shutdown]
      })

    args = [path, "--exits", "--trials", "1"]
    Diff.run(args)
    assert_received {:mix_shell, :info, ["BEAM trials: 1. Distinct joint outcomes: 1." <> _]}
    assert_received {:mix_shell, :info, ["Model results not sampled: 0"]}

    # Both reasons are allowed. Changing only the model's exit reason
    # must still break the comparison.
    fixed = "reason |-> reason]]\n  /\\ frame'  = [frame EXCEPT ![p] = DeadFrame]"
    change = {String.replace(fixed, "|-> reason", ~s/|-> TAtom("shutdown")/), fixed}

    GlaPlus.Fuzz.Race.with_kernel(change, fn ->
      assert catch_exit(Diff.run(args)) == {:shutdown, 1}
      assert_received {:mix_shell, :error, [out]}
      assert out =~ "missing from the model"
      assert out =~ "alice: {:ok, {:exit, :normal}}"
      assert out =~ "bob: {:exit, :normal}"
      assert out =~ "bob: {:exit, :shutdown}"
    end)
  end

  @tag :full
  @tag :tlc
  test "one nonportable model outcome prevents sampling even with a plain alternative", %{
    tmp_dir: dir
  } do
    File.write!(Path.join(dir, "pid.ex"), """
    defmodule Fix.DiffPid do
      def offer(peer), do: send(peer, :ready)
      def wait do
        receive do
          :ready -> :ok
        after
          0 -> %{owner: self()}
        end
      end
    end
    """)

    path =
      scenario(dir, %{
        files: ["pid.ex"],
        clients: [alice: {Fix.DiffPid, :wait, []}, bob: {Fix.DiffPid, :offer, [{:pid, :alice}]}]
      })

    assert catch_exit(Diff.run([path, "--exits", "--trials", "1"])) == {:shutdown, 2}
    assert_received {:mix_shell, :error, [out]}
    assert out =~ "model: alice"
    assert out =~ "pid"
  end

  test "mailboxes need live clients as the only senders", %{tmp_dir: dir} do
    s = %{clients: [alice: {Fix.Client, :run, []}]}
    path = scenario(dir, s)
    assert catch_exit(Diff.run([path, "--exits", "--mailboxes"])) == {:shutdown, 3}
    assert_received {:mix_shell, :error, ["mix gla.diff: usage:" <> _]}
    assert {:incomplete, why} = GlaPlus.Diff.prepare(path, :mailboxes)
    assert why =~ "keep_alive"

    with_server = Map.merge(s, %{keep_alive: [:alice], servers: [log: {Fix.Server, nil}]})
    assert {:incomplete, why} = GlaPlus.Diff.prepare(scenario(dir, with_server), :mailboxes)
    assert why =~ "only clients"

    dying =
      GlaPlus.Scenario.new(%{
        name: "die",
        clients: [alice: {:erlang, :exit, [:normal]}],
        keep_alive: [:alice]
      })

    assert {:incomplete, "alice exited: :normal"} = GlaPlus.Diff.trial(dying, [], 1, :mailboxes)
  end

  def kill_parked(peer, test) do
    send(test, {:killer, self()})
    wait_for_return(peer)
    mon = Process.monitor(peer)
    Process.exit(peer, :kill)

    receive do
      {:DOWN, ^mon, :process, ^peer, :killed} -> :ok
    end
  end

  defp wait_for_return(peer) do
    case Process.info(peer, :current_function) do
      {:current_function, {GlaPlus.Diff, :park, 2}} ->
        :ok

      _ ->
        Process.sleep(1)
        wait_for_return(peer)
    end
  end

  test "a later sender dies after returning while the first client needs its marker" do
    scenario = %{
      clients: [
        alice: {__MODULE__, :kill_parked, [{:pid, :bob}, self()]},
        bob: {:erlang, :node, []}
      ],
      keep_alive: [:alice, :bob],
      servers: [],
      statems: [],
      registered: []
    }

    task = Task.async(fn -> GlaPlus.Diff.trial(scenario, [], 1, :mailboxes) end)
    assert_receive {:killer, pid}, 1_000

    try do
      assert {:incomplete, "bob died before the mailbox snapshot"} = Task.await(task)
    after
      Process.exit(pid, :kill)
    end
  end

  @tag :full
  @tag :tlc
  test "mailboxes preserve skipped messages, raw casts and late sends", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "mail.ex"), """
    defmodule Fix.DiffMail do
      def wait do
        receive do
          :done -> :ok
        end
      end

      def post(peer) do
        send(peer, {:cast, :early})
        GenServer.cast(peer, :request)
        send(peer, :done)
        send(peer, :late)
      end
    end
    """)

    mail = %{
      files: ["mail.ex"],
      clients: [alice: {Fix.DiffMail, :wait, []}, bob: {Fix.DiffMail, :post, [{:pid, :alice}]}],
      keep_alive: [:alice, :bob]
    }

    path = scenario(dir, mail)
    args = [path, "--mailboxes", "--trials", "2"]
    Diff.run(args)
    assert_received {:mix_shell, :info, ["BEAM trials: 2. Distinct joint outcomes: 1." <> _]}
    assert_received {:mix_shell, :info, ["Model results not sampled: 0"]}

    delayed = scenario(dir, Map.put(mail, :async_signals, :all))
    Diff.run([delayed, "--mailboxes", "--trials", "1"])
    assert_received {:mix_shell, :info, ["Model results not sampled: 0"]}
    scenario(dir, mail)

    # Losing queued messages on return leaves each return value unchanged.
    fixed = ~S|mbox'   = IF p \in KeepAlive THEN mb ELSE [mb EXCEPT ![p] = <<>>]|
    change = {~S|mbox'   = [mb EXCEPT ![p] = <<>>]|, fixed}

    GlaPlus.Fuzz.Race.with_kernel(change, fn ->
      assert catch_exit(Diff.run(args)) == {:shutdown, 1}
      assert_received {:mix_shell, :error, [out]}
      assert out =~ "missing from the model"
      assert out =~ ~S|messages: [{:cast, :early}, {:"$gen_cast", :request}, :late]|
    end)
  end

  @tag :full
  @tag :tlc
  test "reject undrained senders and nonportable queued messages", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "invalid.ex"), """
    defmodule Fix.DiffInvalid do
      def worker do
        spawn(fn -> :ok end)
        :ok
      end
      def timer do
        Process.send_after(self(), :late, 1)
        :ok
      end
      def pid do
        send(self(), %{owner: self()})
        :ok
      end
    end
    """)

    for {fun, issue} <- [
          worker: "GlaDiffNoWorkers",
          timer: "GlaDiffNoTimers",
          pid: "model: alice"
        ] do
      path =
        scenario(dir, %{
          files: ["invalid.ex"],
          clients: [alice: {Fix.DiffInvalid, fun, []}],
          keep_alive: [:alice],
          clock: :quiet
        })

      assert catch_exit(Diff.run([path, "--mailboxes", "--trials", "1"])) == {:shutdown, 2}
      assert_received {:mix_shell, :error, [why]}
      assert why =~ issue
    end
  end

  @tag :full
  @tag :tlc
  test "a violation of an original property is separate from the observed returns" do
    Diff.run(["examples/counter/lost_update.exs", "--trials", "2"])
    assert_received {:mix_shell, :info, [header]}
    assert header =~ "client returns only"
    assert_received {:mix_shell, :info, [sample]}
    assert sample =~ "BEAM trials: 2. Distinct joint returns: 1."
    assert_received {:mix_shell, :info, [out]}
    assert out =~ "Model results not sampled: 0"
  end

  @tag :full
  @tag :tlc
  test "a joint return the sample misses and the same race with a model fault", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "race.ex"), """
    defmodule Fix.DiffRace do
      def race(peer) do
        send(peer, :ready)
        receive do
          :ready -> :both
        after
          0 -> :first
        end
      end
    end
    """)

    path =
      scenario(dir, %{
        files: ["race.ex"],
        clients: [
          alice: {Fix.DiffRace, :race, [{:pid, :bob}]},
          bob: {Fix.DiffRace, :race, [{:pid, :alice}]}
        ],
        keep_alive: [:alice, :bob],
        registered: [:alice]
      })

    refute :code.is_loaded(Fix.DiffRace)
    Diff.run([path, "--trials", "1"])
    assert_received {:mix_shell, :info, ["Model results not sampled: " <> _ = out]}
    assert out =~ "Model results not sampled: 2"
    refute :code.is_loaded(Fix.DiffRace)
    refute Process.whereis(:alice)

    change =
      {~s|result' = [result EXCEPT ![p] = TAtom("wrong")]|, "result' = [result EXCEPT ![p] = v]"}

    GlaPlus.Fuzz.Race.with_kernel(change, fn ->
      assert catch_exit(Diff.run([path, "--trials", "1"])) == {:shutdown, 1}
      assert_received {:mix_shell, :error, [out]}
      assert out =~ "missing from the model"
      assert out =~ "alice:"
      assert out =~ "bob:"
      assert out =~ ":wrong"
    end)
  end

  @tag :full
  @tag :tlc
  test "a bounded model or a timed out real trial gives no comparison", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "wait.ex"), """
    defmodule Fix.DiffWait do
      def run do
        Process.sleep(2000)
        :ok
      end
    end
    """)

    s = %{files: ["wait.ex"], clients: [alice: {Fix.DiffWait, :run, []}], clock: :quiet}
    assert catch_exit(Diff.run([scenario(dir, s)])) == {:shutdown, 2}
    assert_received {:mix_shell, :error, [why]}
    assert why =~ "clock bound exceeded"

    path = scenario(dir, Map.put(s, :bounds, %{max_int: 2000}))
    assert catch_exit(Diff.run([path, "--timeout", "1"])) == {:shutdown, 2}
    assert_received {:mix_shell, :error, [out]}
    assert out =~ "trial 1: peer timed out"
  end
end
