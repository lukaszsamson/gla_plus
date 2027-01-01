defmodule GlaPlus.DiffNodesTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Diff, Scenario}

  @moduletag :tmp_dir
  @moduletag timeout: 120_000

  defp sample(dir, parts) do
    path = Path.join(dir, "trial.exs")
    File.write!(path, inspect(Map.merge(%{name: "diff_nodes", files: ["clients.ex"]}, parts)))
    path
  end

  test "reject snapshots, server setup and restarts before running clients" do
    s =
      Scenario.new(%{
        name: "diff_nodes",
        nodes: [west: [:alice], east: [:bob]],
        clients: [alice: {Fix.Left, :run, []}, bob: {Fix.Right, :run, []}]
      })

    for mode <- [:mailboxes, :resources] do
      assert {:incomplete, why} = Diff.prepare(s, mode)
      assert why =~ "one node"
    end

    assert {:incomplete, why} = Diff.prepare(%{s | servers: [log: {Fix.Log, 0}]})
    assert why =~ "clients-only"

    assert {:incomplete, why} =
             Diff.prepare(%{s | restart: [east: [bob2: {Fix.Right, :run, []}]]})

    assert why =~ "restarts"
  end

  @tag :full
  test "an unfinished client gives an incomplete trial" do
    s =
      Scenario.new(%{
        name: "diff_sleep",
        nodes: [west: [:alice], east: [:bob]],
        clients: [alice: {:timer, :sleep, [:infinity]}, bob: {:erlang, :node, []}]
      })

    assert {:incomplete, why} = Diff.Nodes.run(s, [], 1, 200, :returns)
    assert why =~ "timed out"
  end

  @tag :full
  @tag :tlc
  test "an unprojected remote pid prevents a comparison", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "clients.ex"), """
    defmodule Fix.DiffWho do
      def who(peer), do: %{pid: peer}
    end
    """)

    path =
      sample(dir, %{
        nodes: [west: [:alice], east: [:bob]],
        clients: [
          alice: {Fix.DiffWho, :who, [{:pid, :bob}]},
          bob: {Fix.DiffWho, :who, [{:pid, :alice}]}
        ]
      })

    assert {:incomplete, reason} = Diff.run(path, 1, 5_000)
    assert reason =~ "possible pid"
  end

  @tag :full
  @tag :tlc
  test "the joint result includes the ordered history of remote group changes", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "clients.ex"), """
    defmodule Fix.DiffGroup do
      def watch(member) do
        {:ok, _} = :pg.start_link(:team)
        {r, []} = :pg.monitor(:team, :red)
        send(member, :go)
        joined = event(r, member)
        send(member, :seen)
        [joined, event(r, member)]
      end

      defp event(r, member) do
        receive do
          {^r, what, :red, [^member]} -> {what, node(member)}
        end
      end

      def change do
        receive do: (:go -> :ok)
        {:ok, _} = :pg.start_link(:team)
        :ok = :pg.join(:team, :red, self())
        receive do: (:seen -> :ok)
        :pg.leave(:team, :red, self())
      end
    end
    """)

    path =
      sample(dir, %{
        nodes: [west: [:alice], east: [:bob]],
        clients: [
          alice: {Fix.DiffGroup, :watch, [{:pid, :bob}]},
          bob: {Fix.DiffGroup, :change, []}
        ],
        keep_alive: [:alice, :bob]
      })

    assert {:sampled, 1, unseen} = Diff.run(path, 2, 5_000)
    assert MapSet.size(unseen) == 0

    # A model sending a second join instead of the leave must disagree.
    fixed = "w.ref, TAtom(action), gla_group, TList(pids)"
    change = {String.replace(fixed, "TAtom(action)", ~s[TAtom("join")]), fixed}

    GlaPlus.Fuzz.Race.with_kernel(change, fn ->
      assert {:missing, 1, %{alice: [join: :east, leave: :east], bob: :ok}, model} =
               Diff.run(path, 1, 5_000)

      assert model == MapSet.new([%{alice: [join: :east, join: :east], bob: :ok}])
    end)
  end

  @tag :full
  @tag :tlc
  test "three nodes use the actual partial mesh and the assigned registered client", %{
    tmp_dir: dir
  } do
    File.write!(Path.join(dir, "clients.ex"), """
    defmodule Fix.DiffThree do
      def peers, do: length(Node.list())
      def stop, do: exit(:shutdown)
      def local, do: {node(), Process.whereis(:denise) == self()}
      def ask(other), do: {node(other), :lists.member(node(other), Node.list())}
    end
    """)

    path =
      sample(dir, %{
        nodes: [a: [:alice, :denise], b: [:bob], c: [:carol]],
        clients: [
          alice: {Fix.DiffThree, :ask, [{:pid, :carol}]},
          bob: {Fix.DiffThree, :peers, []},
          carol: {Fix.DiffThree, :stop, []},
          denise: {Fix.DiffThree, :local, []}
        ],
        registered: [:denise],
        expect_exit: [carol: :shutdown],
        auto_connect: false,
        links: [a: :b, b: :c]
      })

    assert {:sampled, 1, unseen} = Diff.run(path, 1, 5_000, :exits)
    assert MapSet.size(unseen) == 0
  end
end
