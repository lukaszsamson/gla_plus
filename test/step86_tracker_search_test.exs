defmodule GlaPlus.Step86TrackerSearchTest do
  @moduledoc """
  phoenix_pubsub #148 and #214 as searches: the scripts of step 82 with
  the schedule taken out (`test/fixtures/tracker_search.ex`). The code
  under test is the unmodified `Phoenix.Tracker.State`; every "what
  happens next" is a `GlaPlus.Model.choose/1`. Each schedule the checker
  finds is then run on the BEAM against the real module, with the choices
  read from the counterexample's trace.

  #148. Alice is tracked on a, b has only heard her first value, a has
  updated it twice, c is new. Searched: the order in which c merges a's
  last heartbeat delta, b's transfer and a's transfer (6 orders), and
  whether and where c is told to drop the pid (5 places, or never).

    * "a leave does not crash" (the generic NoCrash): a counterexample of
      three choices, the delta, then b's stale transfer, then the leave.
      `State.leave/2` ends with `{:badmatch, 2}`: the pid index has two
      rows for the pid.
    * "a live presence is listed with its newest value": a counterexample,
      the delta, b's transfer, a's transfer. c lists nothing, and another
      transfer from a does not bring her back.

  With "keep the higher clock" (`Upstream.keep_higher_clock_ebin/0`, the
  direction of PR #213) the second property passes for all orders. The
  first does not: b's transfer FIRST, then the delta, then the leave
  still ends with `{:badmatch, 2}`. There the join in the delta is the
  newer one, so nothing is kept back; it replaces a value whose leave c
  never heard (it was in a heartbeat c missed), and the pid index gets a
  second row. This is the pid index finding of step 10
  (PidIndexMatchesValues), reached here by a leave. Reporting the
  overwritten value as a leave as well
  (`Upstream.keep_higher_and_report_ebin/0`) passes both properties.

  #214. The same `{topic, pid, key}` is added on a and on b; each add
  goes to the three other replicas of four, in an order the checker
  chooses (6 merges). Property: two replicas that have received the same
  adds list the same metadata. A counterexample of two choices: a merges
  b's add, b merges a's, and each now lists the other's metadata. No
  order of the six merges ends in agreement, and none of the candidate
  changes to `merge/3` in `GlaPlus.Upstream` changes that: they all look
  at tags of one replica.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, Fix.TrackerSearch}
  @file_ "test/fixtures/tracker_search.ex"
  @modules [Phoenix.Tracker.State, Phoenix.Tracker.Clock, Phoenix.Tracker.DeltaGeneration]
  @newest [%{v: "second"}]

  setup_all do
    ebin = Upstream.ebin(:phoenix_pubsub)
    Logger.configure(level: :none)
    Loader.compile_file(@file_)
    {:ok, ebin: ebin}
  end

  defp search(name, fun, ebin, opts) do
    Check.run(
      Map.merge(
        %{
          name: name,
          ebin: [ebin],
          files: [@file_],
          modules: @modules,
          clients: [c1: {Fix.TrackerSearch, fun, []}],
          bounds: %{max_mailbox: 1, min_int: 0, max_int: 100_000},
          observe: {Fix.TrackerSearch, :outcome}
        },
        Map.new(opts)
      )
    )
  end

  defp no_crash(name, ebin), do: search(name, :stale, ebin, [])

  defp newest(name, ebin),
    do:
      search(name, :stale, ebin,
        allow_crash: true,
        finally: [{Fix.TrackerSearch, :newest_listed}]
      )

  defp agree(name, ebin),
    do: search(name, :add_add, ebin, finally: [{Fix.TrackerSearch, :same_updates_agree}])

  # the choices of a counterexample, in order
  defp choices(r) do
    for step <- r.trace,
        [_, choice] <- [Regex.run(~r/chooses :(\w+)/, step.text)],
        do: String.to_atom(choice)
  end

  # The same function on the BEAM, against the module the VM has loaded
  # (the pinned, unmodified one), taking the given choices.
  defp beam(fun, choices) do
    Task.await(
      Task.async(fn ->
        Process.put(:gla_choices, choices)

        try do
          {:ok, apply(Fix.TrackerSearch, fun, []), Process.get(:gla_choices)}
        rescue
          e in MatchError -> {:exit, {:badmatch, e.term}, Process.get(:gla_choices)}
        end
      end)
    )
  end

  # `Fix.TrackerSearch.stale/0` with the given choices in another VM that
  # loads Phoenix.Tracker.State from `ebin`. Prints the result, or the
  # MatchError's term.
  defp beam_with(ebin, choices) do
    code = """
    Process.put(:gla_choices, #{inspect(choices)})

    try do
      IO.puts(inspect(Fix.TrackerSearch.stale()))
    rescue
      e in MatchError -> IO.puts(inspect({:badmatch, e.term}))
    end
    """

    args = ["-pa", ebin, "-r", "lib/gla_plus/model.ex", "-r", @file_, "-e", code]
    {out, 0} = System.cmd(System.find_executable("elixir"), args, stderr_to_stdout: true)
    out |> String.split("\n", trim: true) |> List.last()
  end

  describe "#148, upstream" do
    test "a leave crashes: the checker finds the order, the BEAM crashes the same way", %{
      ebin: ebin
    } do
      r = no_crash("trk_search_148_crash", ebin)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "NoCrash"
      assert List.last(r.trace).text =~ "EXITS with {{:badmatch, 2}, []}"

      found = choices(r)
      # the stale transfer and the delta, in either order, then the leave
      assert List.last(found) == :leave
      assert :stale in found and :delta in found
      assert {:exit, {:badmatch, 2}, []} = beam(:stale, found)
    end

    test "a live presence is lost: the checker finds the order, the BEAM loses it too", %{
      ebin: ebin
    } do
      r = newest("trk_search_148_newest", ebin)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.TrackerSearch.newest_listed/1"

      found = choices(r)
      assert :leave not in found
      assert {:ok, {:kept, metas, _pid_rows, _value_rows} = result, []} = beam(:stale, found)
      assert metas != @newest
      # what the BEAM ends with is an outcome of the model
      assert {:ok, result} in r.terminals
      # and other orders are fine
      assert {:ok, {:kept, @newest, 1, 1}} in r.terminals
    end

    test "the two orders the checker found (2026-12-02), on the BEAM" do
      assert {:exit, {:badmatch, 2}, []} = beam(:stale, [:delta, :stale, :leave])
      assert {:ok, {:kept, [], 0, 0}, []} = beam(:stale, [:delta, :stale, :fresh, :done])
      # the owner's transfer before the stale one: nothing is wrong
      assert {:ok, {:kept, @newest, 1, 1}, []} = beam(:stale, [:fresh, :stale, :delta, :done])
    end
  end

  describe "#148 with 'keep the higher clock'" do
    test "the newest value is listed in every order" do
      r = newest("trk_search_148_newest_kept", Upstream.keep_higher_clock_ebin())
      assert r.kind == :pass and r.exhaustive, Check.format(r)

      for {:ok, {:kept, metas, _pid_rows, _value_rows}} <- r.terminals,
          do: assert(metas == @newest)
    end

    test "a leave still crashes when the stale transfer comes BEFORE the newer delta" do
      ebin = Upstream.keep_higher_clock_ebin()
      r = no_crash("trk_search_148_crash_kept", ebin)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "NoCrash"
      assert List.last(r.trace).text =~ "EXITS with {{:badmatch, 2}, []}"

      # not the order of #148: nothing older is merged after something newer
      found = choices(r)
      assert found == [:stale, :delta, :leave]

      # on the BEAM: the patched module in a VM of its own (this one has the
      # unmodified module loaded), and the unmodified module here
      assert beam_with(ebin, found) == "{:badmatch, 2}"
      assert {:exit, {:badmatch, 2}, []} = beam(:stale, found)
    end

    test "and reporting an overwritten value as a leave: both properties pass" do
      ebin = Upstream.keep_higher_and_report_ebin()

      r = no_crash("trk_search_148_crash_report", ebin)
      assert r.kind == :pass and r.exhaustive, Check.format(r)

      r = newest("trk_search_148_newest_report", ebin)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      # one row in the pid index per value, in every order
      for {:ok, {_left, _metas, pid_rows, value_rows}} <- r.terminals,
          do: assert(pid_rows == value_rows)
    end
  end

  describe "#214" do
    test "upstream: replicas with the same adds disagree; found, and the same on the BEAM", %{
      ebin: ebin
    } do
      r = agree("trk_search_214", ebin)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.TrackerSearch.same_updates_agree/1"

      found = choices(r)
      assert length(found) == 2
      assert {:ok, {:disagree, {x, metas_x}, {y, metas_y}} = result, []} = beam(:add_add, found)
      assert x != y and metas_x != metas_y
      assert {:ok, result} in r.terminals

      # no order of the six merges ends in agreement
      assert {:ok, :agree} not in r.terminals
    end

    test "the order the checker found (2026-12-02), and the script of step 82, on the BEAM" do
      # two replicas exchange their adds and swap values
      assert {:ok, {:disagree, {:a, [%{from: :b}]}, {:b, [%{from: :a}]}}, []} =
               beam(:add_add, [:a_to_b, :b_to_a])

      # c and d merge the two adds in different orders
      assert {:ok, {:disagree, {:c, [%{from: :b}]}, {:d, [%{from: :a}]}}, []} =
               beam(:add_add, [:a_to_c, :b_to_c, :b_to_d, :a_to_d])
    end

    test "none of the candidate changes to merge/3 makes them agree" do
      for {name, variant} <- [
            {"keep_higher", Upstream.keep_higher_clock_ebin()},
            {"keep_higher_report", Upstream.keep_higher_and_report_ebin()},
            {"replace_as_leave", Upstream.replace_as_leave_ebin()},
            {"relearn", Upstream.relearn_overwritten_ebin()},
            {"filter_insert", Upstream.filter_insert_only_ebin()}
          ] do
        r = agree("trk_search_214_" <> name, variant)
        assert r.kind == :counterexample, name <> "\n" <> Check.format(r)
        assert r.property == "Fix.TrackerSearch.same_updates_agree/1"
        assert {:ok, :agree} not in r.terminals
      end
    end
  end
end
