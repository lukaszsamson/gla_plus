Code.require_file("fixtures/membership221.ex", __DIR__)
Code.require_file("fixtures/membership222.ex", __DIR__)

defmodule GlaPlus.Step222VacuousLawTest do
  # Laws.membership_consistent/4 in a check in which it never had a watcher and
  # a membership to compare: no pass, and the reason says what was missing.
  use ExUnit.Case, async: true
  alias GlaPlus.{Check, Laws}
  alias GlaPlus.Laws.Distributed
  alias Fix.Membership221.{Registry, Watcher}
  alias Fix.Membership222, as: N

  @moduletag timeout: 300_000
  @files ["test/fixtures/membership221.ex", "test/fixtures/membership222.ex"]
  @news {Fix.Membership221, :news}
  @members {Fix.Membership221, :members}
  @registry {:pid, :registry}

  defp law(news, members, opts \\ []),
    do: Laws.membership_consistent(news, members, [nil: :alice], opts)

  # bob joins while alice asks who is in
  defp run(name, more) do
    %{
      name: "step222_#{name}",
      files: @files,
      clock: :quiet,
      servers: [registry: {Registry, :ok}, alice: {Watcher, {:once, @registry}}],
      clients: [bob: {Fix.Membership221, :join, [@registry]}]
    }
    |> Map.merge(Map.new(more))
    |> Check.run()
  end

  defp vacuous(r, reason) do
    assert r.kind == :not_covered, Check.format(r)
    assert r.reason =~ "vacuous: GlaPlus.Laws.membership_consistent/4 compared no watcher"
    assert r.reason =~ reason
    assert Check.format(r) =~ "NOT COVERED  "
    r
  end

  describe "in the model" do
    @describetag :tlc

    test "no snapshot, no membership, or a when: that is never true: at the ends" do
      for {name, law, reason} <- [
            {"news", law({N, :no_news}, @members),
             "at any end of a run (finally:): Fix.Membership222.no_news returned nil, no snapshot, for every watcher"},
            {"members", law(@news, {N, :no_members}),
             "at any end of a run (finally:): Fix.Membership222.no_members returned nil, no membership, for a watcher that had a snapshot"},
            {"when", law(@news, @members, when: {N, :never}),
             "at any end of a run (finally:): when: Fix.Membership222.never was false"}
          ] do
        assert vacuous(run("end_#{name}", finally: [law]), reason).exhaustive
      end
    end

    test "nodes that are apart at every end" do
      apart = [
        servers: [registry: {Registry, :ok}, alice: {Watcher, {:once, @registry}}],
        clients: [bob: {N, :cut, [:left]}],
        nodes: [left: [:registry], right: [:alice, :bob]],
        auto_connect: false,
        allow_crash: true,
        finally: [Laws.membership_consistent(@news, @members, right: :alice)]
      ]

      vacuous(run("apart", apart), "at any end of a run (finally:): nodes were still apart")

      # (another when: can compare them)
      law = Laws.membership_consistent(@news, @members, [right: :alice], when: {N, :always})
      r = run("apart_when", Keyword.put(apart, :finally, [law]))
      assert r.kind == :pass, Check.format(r)
    end

    test "in invariants: the nearest that any state came to a comparison" do
      for {name, law, reason} <- [
            {"news", law({N, :no_news}, @members), "Fix.Membership222.no_news returned nil"},
            {"members", law(@news, {N, :no_members}),
             "Fix.Membership222.no_members returned nil"},
            {"when", law(@news, @members, when: {N, :never}),
             "when: Fix.Membership222.never was false"}
          ],
          do:
            vacuous(
              run("inv_#{name}", invariants: [law]),
              "in any state (invariants:): " <> reason
            )
    end

    test "one end in which something is compared is enough, and costs no states" do
      late = [
        clients: [bob: {N, :either, []}],
        finally: [law({N, :news_unless_late}, @members)]
      ]

      r = run("some", late)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      none = run("none", Keyword.delete(late, :finally))
      assert r.stats.distinct == none.stats.distinct
    end

    test "beside an entry of cover: that is not reached, and in random runs" do
      law = law({N, :no_news}, @members)
      cover = [told: Laws.covers_membership({N, :no_news}, @members, nil: :alice)]
      r = run("cover", finally: [law], cover: cover)
      assert vacuous(r, "no snapshot").reason =~ "no run reached told"

      r = run("random", finally: [law], search: {:random, runs: 20, depth: 60, seed: 1})
      assert r.kind == :no_violation_found, Check.format(r)
      assert Enum.any?(r.limits, &(&1 =~ "vacuous: " and &1 =~ "in these random runs"))
    end
  end

  test "what the law could compare in a state" do
    view = %{gla_settled: true, down: [], told: %{v: nil, w: {[], []}}, members: []}

    ask = fn view, watchers, mode ->
      Distributed.membership_compared(
        view,
        {__MODULE__, :told},
        {__MODULE__, :in?},
        watchers,
        false,
        false,
        mode
      )
    end

    assert ask.(view, [nil: :w], :settled) == :compared
    assert ask.(view, [nil: :v, nil: :w], :settled) == :compared
    assert ask.(view, [nil: :v], :settled) == :no_news
    assert ask.(%{view | members: nil}, [nil: :w, nil: :v], :settled) == :no_members
    assert ask.(%{view | gla_settled: false}, [nil: :w], :settled) == :unsettled
    assert ask.(view, [nil: :w], {N, :never}) == :unsettled
    assert ask.(%{view | down: [:n]}, [n: :w], :settled) == :down
  end

  def told(view, watcher), do: view.told[watcher]
  def in?(view, _watcher), do: view.members
end
