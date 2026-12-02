defmodule GlaPlus.Step90GroupTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 1_400_000
  @compile {:no_warn_undefined, [Fix.GroupData, Fix.GroupEts, Group.Replica.Data]}

  @data_file "test/fixtures/group_data.ex"
  @data_modules [Group.Replica.Data, Group.Replica.WireProtocol]

  setup_all do
    ebin = Upstream.ebin(:group)
    Logger.configure(level: :none)
    Loader.compile_file(@data_file)
    {:ok, ebin: ebin}
  end

  defp report(name, r) do
    if System.get_env("GLA_STEP90_PRINT") do
      IO.puts(
        "\n== #{name}: #{r.kind} #{inspect(r.property)} #{inspect(r.stats)}\n#{Check.format(r)}\n#{inspect(r.terminals, limit: :infinity)}"
      )
    end

    r
  end

  defp data(name, fun, args, ebin, opts \\ []) do
    report(
      name,
      Check.run(
        Map.merge(
          %{
            name: "group_#{name}",
            ebin: [ebin],
            files: [@data_file],
            modules: @data_modules,
            clients: [c1: {Fix.GroupData, fun, args}],
            stubs:
              Map.put(
                Fix.GroupEts.stubs(),
                {Group.Replica.WireProtocol, :new_generation, 0},
                {Fix.GroupData, :generation}
              ),
            bounds: %{max_mailbox: 1, min_int: -4, max_int: 1000},
            finally: [{Fix.GroupData, :never_wrong}],
            observe: {Fix.GroupData, :outcome},
            timeout: 900
          },
          Map.new(opts)
        )
      )
    )
  end

  # The same function on the BEAM, against the module the VM has loaded
  # (the pinned, unmodified one) and real ETS, taking the given choices.
  defp beam(fun, args, choices) do
    Task.await(
      Task.async(fn ->
        Process.put(:gla_choices, choices)
        apply(Fix.GroupData, fun, args)
      end)
    )
  end

  # `runs` sequences of `steps` choices each, drawn with a fixed seed
  defp beam_random(fun, args, options, steps, runs) do
    :rand.seed(:exsss, {90, 90, 90})

    for _ <- 1..runs do
      choices = for _ <- 1..steps, do: Enum.random(options)
      {choices, beam(fun, args, choices)}
    end
    |> Enum.reject(fn {_choices, result} -> result == :ok end)
  end

  describe "Group.Replica.Data alone" do
    test "the membership counts are the rows, after any three changes", %{ebin: ebin} do
      r = data("counts", :counts, [3], ebin)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [{:ok, :ok}]

      # and on the BEAM, with real ETS: 2000 runs of 12 changes
      assert beam_random(:counts, [12], Fix.GroupData.count_ops(), 12, 2000) == []
    end

    test "the journal: bounded, without gaps, and a repair starts where it is asked to", %{
      ebin: ebin
    } do
      r = data("journal", :journal, [5, 2], ebin)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [{:ok, :ok}]

      assert beam_random(:journal, [14, 3], Fix.GroupData.journal_ops(), 14, 2000) == []
    end

    test "remote authority: a lane is enabled only with the newest authority", %{ebin: ebin} do
      r = data("authority", :authority, [4], ebin)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [{:ok, :ok}]

      assert beam_random(:authority, [16], Fix.GroupData.requests(), 16, 4000) == []
    end
  end

  # That these properties can fail: one guard of Data removed at a time
  # (copies of the checkout; the module this VM has loaded stays the
  # unmodified one).
  describe "mutants of Group.Replica.Data" do
    test "a batch that names a membership twice counts it twice: found" do
      ebin =
        Upstream.group_data_mutant_ebin(
          "mutant-count-twice",
          "            Map.put(transitions, member, {initial, entry})\n",
          "            Map.put(transitions, member, {nil, entry})\n"
        )

      r = data("mutant_counts", :counts, [3], ebin, allow_crash: true)
      assert r.kind == :counterexample, Check.format(r)
    end

    test "a prune that does not move the floor: a repair starts at the wrong record: found" do
      ebin =
        Upstream.group_data_mutant_ebin(
          "mutant-floor",
          "{stream_id, head, max(floor, seq + 1), local_applied}",
          "{stream_id, head, floor, local_applied}"
        )

      r = data("mutant_journal", :journal, [5, 2], ebin)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupData.never_wrong/1"
    end

    test "a stale hello is installed: the authority goes back: found" do
      ebin =
        Upstream.group_data_mutant_ebin(
          "mutant-stale-hello",
          "    if stale? do\n      {:reply, :stale, state}",
          "    if false and stale? do\n      {:reply, :stale, state}"
        )

      r = data("mutant_authority", :authority, [4], ebin)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GroupData.never_wrong/1"
    end
  end
end
