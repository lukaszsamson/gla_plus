defmodule GlaPlus.Step122DownInTransitTest do
  @moduledoc """
  The DOWN of a death that is on its way when the link goes. A process
  monitors a living process of another node; that process ends, the
  other side has its own DOWN of it and takes the link away. With
  `async_signals` the DOWN is on its way then, and the link that goes
  makes it `noconnection` (fixture `test/fixtures/down_in_transit.ex`,
  real nodes with `GlaPlus.TwoNodes`).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @trials 3
  @fixture "test/fixtures/down_in_transit.ex"

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_down_transit_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@fixture])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp check(name, left, right, opts) do
    Check.run(
      Map.merge(
        %{
          name: "down_transit_" <> name,
          files: [@fixture],
          nodes: [left: [:alice], right: [:bob]],
          clients: [
            alice: {Fix.DownInTransit, left, [{:pid, :bob}]},
            bob: {Fix.DownInTransit, right, [{:pid, :alice}]}
          ],
          keep_alive: [:alice, :bob],
          checks: [:one_outcome]
        },
        Map.new(opts)
      )
    )
  end

  defp two(name, left, right, opts \\ []) do
    r = check(name, left, right, opts)

    assert (r.kind == :pass and r.exhaustive) or
             {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    {r, Enum.sort(Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})))}
  end

  defp real(dir, left, right),
    do: for(_ <- 1..@trials, do: TwoNodes.run(dir, Fix.DownInTransit, left, right))

  defp ends(whys, bob), do: Enum.sort(for why <- whys, do: {{:ok, why}, {:ok, bob}})

  # The test whose result differs from the kernel before this step: with
  # async_signals that one had normal only, and the nodes show
  # noconnection (bob's node still writes the large message when the
  # link goes, the DOWN is behind it).
  test "async_signals, the link goes behind the death: normal, or noconnection (what the nodes show)",
       %{dir: dir} do
    {r, outcomes} = two("backlog_async", :watches, :backlog_cuts, async_signals: true)
    assert r.kind == :counterexample
    assert outcomes == ends([:normal, :noconnection], :cut)

    seen = real(dir, :watches, :backlog_cuts)
    assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
  end

  test "async_signals, the same with nothing ahead of the DOWN: the two; the nodes show normal",
       %{dir: dir} do
    {_, outcomes} = two("cut_async", :watches, :ends_cuts, async_signals: true)
    assert outcomes == ends([:normal, :noconnection], :cut)

    seen = real(dir, :watches, :ends_cuts)
    assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
  end

  # Not changed by this step, and less than the nodes show: without the
  # option a death and its DOWN on another node are one moment (an
  # assumption the result lists), so no DOWN is on its way when bob
  # takes the link away.
  test "without async_signals: normal only" do
    for right <- [:ends_cuts, :backlog_cuts] do
      {r, outcomes} = two("sync_#{right}", :watches, right)
      assert r.kind == :pass
      assert outcomes == ends([:normal], :cut)
    end
  end

  test "no link goes: normal", %{dir: dir} do
    for {tag, opts} <- [{"", []}, {"_async", [async_signals: true]}] do
      {r, outcomes} = two("stays" <> tag, :watches, :ends, opts)
      assert r.kind == :pass
      assert outcomes == ends([:normal], :stays)
    end

    assert Enum.uniq(real(dir, :watches, :ends)) == ends([:normal], :stays)
  end

  test "the link goes when the DOWN has been received: normal", %{dir: dir} do
    for {tag, opts} <- [{"", []}, {"_async", [async_signals: true]}] do
      {r, outcomes} = two("late" <> tag, :watches_tells, :ends_cuts_late, opts)
      assert r.kind == :pass
      assert outcomes == ends([:normal], :cut)
    end

    assert Enum.uniq(real(dir, :watches_tells, :ends_cuts_late)) == ends([:normal], :cut)
  end

  # The exit signal of a link is the same case, and the model does not
  # have it: without async_signals the death and the EXIT message are one
  # moment (normal only), and with it a link to a process of another
  # node is refused. The nodes show noconnection with the large message
  # ahead. Nothing is changed for links in this step; the test says what
  # is there.
  test "a link instead of a monitor: the model has normal only, the nodes show noconnection too",
       %{dir: dir} do
    for right <- [:ends_cuts, :backlog_cuts] do
      {r, outcomes} = two("link_#{right}", :links, right)
      assert r.kind == :pass
      assert outcomes == ends([:normal], :cut)
    end

    r = check("link_async", :links, :ends_cuts, async_signals: true)
    assert r.kind == :unsupported, Check.format(r)
    assert Check.format(r) =~ "remote links, exit signals and stop requests are not modelled"

    seen = real(dir, :links, :backlog_cuts) ++ real(dir, :links, :ends_cuts)
    assert Enum.uniq(seen) -- ends([:normal, :noconnection], :cut) == []
  end

  # The DOWN of the call's monitor is on its way when the link goes: the
  # caller exits with nodedown where the server ended with normal.
  test "GenServer.call to a server that ends without a reply, and the link goes", %{dir: dir} do
    {r, outcomes} = two("call", :asks, :serves_cuts)
    assert r.kind == :pass
    assert outcomes == ends([:normal], :cut)

    {_, outcomes} = two("call_async", :asks, :serves_cuts, async_signals: true)
    assert outcomes == ends([:nodedown, :normal], :cut)

    seen = real(dir, :asks, :serves_cuts)
    assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
  end

  test "the result says it" do
    {r, _} = two("assumes", :watches, :ends)
    delivery = Enum.find(r.assumptions, &String.starts_with?(&1, "delivery:"))
    assert delivery =~ "the DOWN message of a death that is on its way when the link goes"
  end
end
