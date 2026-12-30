defmodule GlaPlus.Step120DeadMonitorTest do
  @moduledoc """
  A monitor of a pid of another node whose process is gone, and the link
  goes. The monitor request travels to the other node and `noproc`
  travels back; a link that goes in between gives `noconnection`
  (fixture `test/fixtures/late_lookup.ex`, real nodes with
  `GlaPlus.TwoNodes`).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @trials 3
  @fixture "test/fixtures/late_lookup.ex"

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_dead_monitor_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@fixture])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp two(name, left, right, opts \\ []) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "dead_monitor_" <> name,
            files: [@fixture],
            nodes: [left: [:alice], right: [:bob]],
            clients: [
              alice: {Fix.LateLookup, left, [{:pid, :bob}]},
              bob: {Fix.LateLookup, right, [{:pid, :alice}]}
            ],
            keep_alive: [:alice, :bob],
            checks: [:one_outcome]
          },
          Map.new(opts)
        ),
        one_outcome_trace: false
      )

    assert (r.kind == :pass and r.exhaustive) or
             {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    {r, Enum.sort(Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})))}
  end

  defp real(dir, left, right, trials \\ @trials),
    do: for(_ <- 1..trials, do: RealRuns.two(dir, Fix.LateLookup, left, right))

  defp both(bob), do: Enum.sort(for why <- [:noproc, :noconnection], do: {{:ok, why}, bob})

  # The test whose result differs from the kernel before this step: that
  # one had noproc only, and the nodes show noconnection.
  test "the link goes after the monitor: noproc, or noconnection (what the nodes show)", %{
    dir: dir
  } do
    {r, outcomes} = two("cut", :watches_dead_cut, :sends_dead)
    assert r.kind == :counterexample
    assert outcomes == both({:ok, :sent})

    seen = real(dir, :watches_dead_cut, :sends_dead)
    assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
  end

  @tag :full
  test "async_signals: the same two" do
    {_, outcomes} = two("cut_async", :watches_dead_cut, :sends_dead, async_signals: true)
    assert outcomes == both({:ok, :sent})
  end

  @tag :full
  test "no link goes: noproc", %{dir: dir} do
    for {tag, opts} <- [{"", []}, {"_async", [async_signals: true]}] do
      {r, outcomes} = two("stays" <> tag, :watches_dead, :sends_dead, opts)
      assert r.kind == :pass
      assert outcomes == [{{:ok, :noproc}, {:ok, :sent}}]
    end

    assert Enum.uniq(real(dir, :watches_dead, :sends_dead)) == [{{:ok, :noproc}, {:ok, :sent}}]
  end

  # The nodes show noproc here: the node's answer is ahead of bob's pong
  # on the connection. The model has noconnection too: what a node sends
  # back has no place among the messages of that node's processes (step
  # 119, the first of its additional runs).
  @tag :full
  test "a round trip after the monitor, then the link goes: the nodes show noproc", %{dir: dir} do
    {_, outcomes} = two("asks_cut", :watches_dead_asks_cut, :sends_dead_pongs)
    assert outcomes == both({:ok, :sent})

    RealRuns.among(real(dir, :watches_dead_asks_cut, :sends_dead_pongs), outcomes)
    run = fn -> hd(real(dir, :watches_dead_asks_cut, :sends_dead_pongs, 1)) end
    RealRuns.shows(run, {{:ok, :noproc}, {:ok, :sent}}, outcomes)
  end

  @tag :full
  test "the monitor is taken away at once: no DOWN message later", %{dir: dir} do
    for {tag, opts} <- [{"", []}, {"_async", [async_signals: true]}] do
      {r, outcomes} = two("demonitor" <> tag, :unwatches_dead, :sends_dead_pongs, opts)
      assert r.kind == :pass
      assert outcomes == [{{:ok, :nothing}, {:ok, :sent}}]
    end

    assert Enum.uniq(real(dir, :unwatches_dead, :sends_dead_pongs)) ==
             [{{:ok, :nothing}, {:ok, :sent}}]
  end

  # (the kernel before had both here: a node that stops ended such a
  # monitor already)
  @tag :full
  test "the node stops after the monitor: noproc or noconnection", %{dir: dir} do
    {_, outcomes} = two("halt", :watches_dead_halt, :sends_dead)

    assert outcomes ==
             Enum.sort(
               for why <- [:noproc, :noconnection],
                   bob <- [{:ok, :sent}, {:exit, :"$nodedown"}],
                   do: {{:ok, why}, bob}
             )

    seen = real(dir, :watches_dead_halt, :sends_dead)
    assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
  end

  @tag :full
  test "GenServer.call to the pid: noproc; and nodedown when the other side takes the link away",
       %{dir: dir} do
    {r, outcomes} = two("call", :asks_dead, :sends_dead_waits)
    assert r.kind == :pass
    assert outcomes == [{{:ok, {:exit, :noproc}}, {:ok, :sent}}]
    assert Enum.uniq(real(dir, :asks_dead, :sends_dead_waits)) == outcomes

    for {tag, opts} <- [{"", []}, {"_async", [async_signals: true]}] do
      {_, outcomes} = two("call_cut" <> tag, :asks_dead, :sends_dead_cuts, opts)

      assert outcomes ==
               Enum.sort(for why <- [:noproc, :nodedown], do: {{:ok, {:exit, why}}, {:ok, :cut}})
    end

    {_, outcomes} = two("call_cut", :asks_dead, :sends_dead_cuts)
    seen = real(dir, :asks_dead, :sends_dead_cuts)
    assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
  end

  # Until step 123 such a run failed GlaNodeStepsOk and was checked again
  # with the steps apart.
  @tag :full
  test "node_steps: :together: the ends of the steps apart" do
    {apart, _} = two("steps_apart", :watches_dead_cut, :sends_dead)
    {r, _} = two("steps_together", :watches_dead_cut, :sends_dead, node_steps: :together)

    assert r.stats[:node_steps_first] == nil, Check.format(r)
    assert Enum.any?(r.assumptions, &String.starts_with?(&1, "node_steps: :together"))
    assert {r.kind, r.property} == {apart.kind, apart.property}
    assert Enum.sort(r.terminals) == Enum.sort(apart.terminals)
    assert r.stats.distinct <= apart.stats.distinct
  end

  test "the result says it" do
    {r, _} = two("assumes", :watches_dead, :sends_dead)
    delivery = Enum.find(r.assumptions, &String.starts_with?(&1, "delivery:"))
    assert delivery =~ "a monitor of a pid of another node is such a signal too"
  end
end
