defmodule GlaPlus.DiffResourcesTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Diff, Scenario}

  @moduletag :tmp_dir

  setup do
    shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(shell) end)
  end

  defp scenario(dir) do
    path = Path.join(dir, "client.ex")

    File.write!(path, """
    defmodule Fix.Resources do
      def owner(peer) do
        Process.link(peer)
        send(peer, self())
        ref = Process.monitor(peer)
        Process.monitor(peer)
        Process.monitor(peer)
        Process.demonitor(ref)
        :ets.new(:one, [:private])
        :ets.new(:two, [:public])
        :ready
      end

      def reader, do: :done

      def named do
        Process.monitor(:bob)
        :ok
      end
    end
    """)

    Scenario.new(%{
      name: "diff_resources",
      files: [path],
      clients: [alice: {Fix.Resources, :owner, [{:pid, :bob}]}, bob: {Fix.Resources, :reader, []}],
      keep_alive: [:alice, :bob]
    })
  end

  test "resource observation requires live clients alone", %{tmp_dir: dir} do
    s = scenario(dir)

    assert {:incomplete, "--resources requires every client in keep_alive"} =
             Diff.prepare(%{s | keep_alive: [:bob]}, :resources)

    assert {:incomplete, "--resources requires a scenario with only clients"} =
             Diff.prepare(%{s | servers: [log: {Fix.Server, 1}]}, :resources)

    assert catch_exit(Mix.Tasks.Gla.Diff.run(~w(path.exs --resources --mailboxes))) ==
             {:shutdown, 3}
  end

  @tag :full
  @tag :tlc
  @tag timeout: 120_000
  test "links, multiple live monitors, and owned tables agree after the last return", %{
    tmp_dir: dir
  } do
    s = scenario(dir)

    s = %{
      s
      | clients: [
          alice: {Fix.Resources, :owner, [{:pid, :function}]},
          function: {Fix.Resources, :reader, []}
        ],
        keep_alive: [:alice, :function],
        async_signals: :all
    }

    path = Path.join(dir, "resource.exs")

    File.write!(
      path,
      inspect(Map.take(s, [:name, :files, :clients, :keep_alive, :async_signals]))
    )

    assert :ok = Mix.Tasks.Gla.Diff.run([path, "--resources", "--trials", "2"])
    assert_received {:mix_shell, :info, ["Model results not sampled: 0"]}
    assert {:ok, outcomes} = Diff.collect(s, :resources)

    assert [
             %{
               alice: %{return: :ready, links: [:function], monitors: %{function: 2}, tables: 2},
               function: %{return: :done, links: [:alice], monitors: %{}, tables: 0}
             }
           ] = Enum.to_list(outcomes)
  end

  @tag :full
  @tag :tlc
  test "a model that leaves a monitor behind differs despite identical returns", %{tmp_dir: dir} do
    s = scenario(dir)
    path = Path.join(dir, "resource.exs")

    File.write!(
      path,
      inspect(Map.take(s, [:name, :files, :clients, :keep_alive, :async_signals]))
    )

    demonitor = ~s|[] op = "demonitor" ->|
    change = {demonitor <> " SysOk(True, sys, mb) [] FALSE ->", demonitor}

    GlaPlus.Fuzz.Race.with_kernel(change, fn ->
      assert {:missing, 1, real, model} = Diff.run(path, 1, 5000, :resources)
      assert %{monitors: %{bob: 2}, return: :ready} = real.alice
      assert [%{alice: %{monitors: %{bob: 3}, return: :ready}}] = Enum.to_list(model)
    end)
  end

  @tag :full
  @tag :tlc
  test "a monitor by registered name does not pass as a direct monitor", %{tmp_dir: dir} do
    s = scenario(dir)

    s = %{
      s
      | registered: [:bob],
        clients: Keyword.put(s.clients, :alice, {Fix.Resources, :named, []})
    }

    assert {:incomplete, reason} = Diff.collect(s, :resources)
    assert reason =~ "GlaDiffDirectMonitors"
  end
end
