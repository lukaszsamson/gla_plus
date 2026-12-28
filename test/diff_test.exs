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
