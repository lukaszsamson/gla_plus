defmodule GlaPlus.Step122DownInTransitTest do
  @moduledoc """
  The DOWN of a death that is on its way when the link goes. A process
  monitors a living process of another node; that process ends, the
  other side has its own DOWN of it and takes the link away. The DOWN is
  on its way then, and the link that goes makes it `noconnection`: with
  `async_signals` since step 122, without it since step 124 (fixture `test/fixtures/down_in_transit.ex`,
  real nodes with `GlaPlus.TwoNodes`).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, TwoNodes}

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
      ),
      one_outcome_trace: false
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
    do: for(_ <- 1..@trials, do: RealRuns.two(dir, Fix.DownInTransit, left, right))

  defp ends(whys, bob), do: Enum.sort(for why <- whys, do: {{:ok, why}, {:ok, bob}})

  # The test whose result differs from the kernel before this step: with
  # async_signals that one had normal only, and the nodes show
  # noconnection (bob's node still writes the large message when the
  # link goes, the DOWN is behind it).
  @tag :full
  test "async_signals, the link goes behind the death: normal, or noconnection (what the nodes show)",
       %{dir: dir} do
    {r, outcomes} = two("backlog_async", :watches, :backlog_cuts, async_signals: true)
    assert r.kind == :counterexample
    assert outcomes == ends([:normal, :noconnection], :cut)

    seen = real(dir, :watches, :backlog_cuts)
    assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
  end

  @tag :full
  test "async_signals, the same with nothing ahead of the DOWN: the two; the nodes show normal",
       %{dir: dir} do
    {_, outcomes} = two("cut_async", :watches, :ends_cuts, async_signals: true)
    assert outcomes == ends([:normal, :noconnection], :cut)

    seen = real(dir, :watches, :ends_cuts)
    assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
  end

  # Step 122 left this at normal only (a death and its DOWN on another
  # node were one moment without the option). Since step 124 the DOWN is
  # on its way, and the model has what the nodes show above.
  @tag :full
  test "without async_signals: the same two" do
    for right <- [:ends_cuts, :backlog_cuts] do
      {r, outcomes} = two("sync_#{right}", :watches, right)
      assert r.kind == :counterexample
      assert outcomes == ends([:normal, :noconnection], :cut)
    end
  end

  @tag :full
  test "no link goes: normal", %{dir: dir} do
    for {tag, opts} <- [{"", []}, {"_async", [async_signals: true]}] do
      {r, outcomes} = two("stays" <> tag, :watches, :ends, opts)
      assert r.kind == :pass
      assert outcomes == ends([:normal], :stays)
    end

    assert Enum.uniq(real(dir, :watches, :ends)) == ends([:normal], :stays)
  end

  @tag :full
  test "the link goes when the DOWN has been received: normal", %{dir: dir} do
    for {tag, opts} <- [{"", []}, {"_async", [async_signals: true]}] do
      {r, outcomes} = two("late" <> tag, :watches_tells, :ends_cuts_late, opts)
      assert r.kind == :pass
      assert outcomes == ends([:normal], :cut)
    end

    assert Enum.uniq(real(dir, :watches_tells, :ends_cuts_late)) == ends([:normal], :cut)
  end

  # The exit signal of a link is the same case. Since step 124 it is on
  # its way without async_signals (step 122 had normal only, where the
  # nodes show noconnection with the large message ahead), and since step
  # 128 a link to a process of another node can be made with the option.
  @tag :full
  test "a link instead of a monitor: normal, or noconnection (what the nodes show)",
       %{dir: dir} do
    for right <- [:ends_cuts, :backlog_cuts], opts <- [[], [async_signals: true]] do
      {r, outcomes} = two("link_#{right}#{if opts != [], do: "_async"}", :links, right, opts)
      assert r.kind == :counterexample
      assert outcomes == ends([:normal, :noconnection], :cut)
    end

    seen = real(dir, :links, :backlog_cuts) ++ real(dir, :links, :ends_cuts)
    assert Enum.uniq(seen) -- ends([:normal, :noconnection], :cut) == []
  end

  # The DOWN of the call's monitor is on its way when the link goes: the
  # caller exits with nodedown where the server ended with normal.
  @tag :full
  test "GenServer.call to a server that ends without a reply, and the link goes", %{dir: dir} do
    {r, outcomes} = two("call", :asks, :serves_cuts)
    assert r.kind == :counterexample
    assert outcomes == ends([:nodedown, :normal], :cut)

    {_, async} = two("call_async", :asks, :serves_cuts, async_signals: true)
    assert async == outcomes

    seen = real(dir, :asks, :serves_cuts)
    assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
  end

  test "the result says it" do
    {r, _} = two("assumes", :watches, :ends)
    delivery = Enum.find(r.assumptions, &String.starts_with?(&1, "delivery:"))
    assert delivery =~ "the DOWN message of a death that is on its way when the link goes"
  end
end
