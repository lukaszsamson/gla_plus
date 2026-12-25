defmodule GlaPlus.Step148LinkSignalsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelCase, Replay, Scenario, ThreeNodes}

  @moduletag :tlc
  @moduletag timeout: 300_000
  @file_ "test/fixtures/link_signals.ex"
  @fix Fix.LinkSignals

  # ---- the same programs on the BEAM
  #
  # One VM for the programs of one node: each client is a process that is
  # given the others' pids, as in the model; one that the scenario keeps
  # alive stays after its function has returned. The programs are run many
  # times, started in a changing order and a changing distance. What the
  # BEAM shows must be an outcome of the model. An outcome of the model
  # that these runs do not show is named in the test, with the reason in
  # the ERTS source why it is one (OTP 28.5.0.8).

  setup_all do
    dir =
      Path.join(
        System.tmp_dir!(),
        "gla_link_signals_#{System.pid()}_#{System.unique_integer([:positive])}"
      )

    :ok = ThreeNodes.compile(dir, [])
    :ok = ModelCase.write_fixture(dir, @file_)
    Code.prepend_path(dir)

    on_exit(fn ->
      Code.delete_path(dir)
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  @runs 4000

  defp spin(0), do: :ok
  defp spin(n), do: spin(n - 1)

  defp real(clients, who, keep \\ nil, runs \\ @runs) do
    keep = keep || Keyword.keys(clients)
    me = self()

    for i <- 1..runs, reduce: %{} do
      seen ->
        procs =
          for {name, {m, f, args}} <- clients do
            pid =
              spawn(fn ->
                pids = receive(do: ({:go, pids} -> pids))

                args =
                  Enum.map(args, fn
                    {:pid, n} -> Keyword.fetch!(pids, n)
                    x -> x
                  end)

                result = apply(m, f, args)
                if name == who, do: send(me, {:result, i, result})
                if name in keep, do: receive(do: (:never -> :ok))
              end)

            {name, pid}
          end

        order = if rem(i, 2) == 0, do: procs, else: Enum.reverse(procs)

        for {_, pid} <- order do
          send(pid, {:go, procs})
          spin(rem(i, 13) * 40)
        end

        value =
          receive do
            {:result, ^i, value} -> value
          after
            5000 -> flunk("no result of #{who} in run #{i}")
          end

        for {_, pid} <- procs do
          ref = Process.monitor(pid)
          Process.exit(pid, :kill)
          receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
        end

        Map.update(seen, value, 1, &(&1 + 1))
    end
  end

  # Every real outcome is one of the model's; `rare` are the model's
  # outcomes that the runs need not show (each test says why it is one).
  defp agree(model, real, rare) do
    seen = MapSet.new(Map.keys(real))

    assert MapSet.subset?(seen, model),
           "the BEAM showed #{inspect(real)}, the model has #{inspect(model)}"

    missing = MapSet.difference(model, seen)

    assert MapSet.subset?(missing, MapSet.new(rare)),
           "not seen in #{@runs} runs: #{inspect(missing)} (seen: #{inspect(real)})"
  end

  defp local(name, clients, who, async) do
    outcomes("#{name}_#{async}", clients, who, %{async_signals: async})
  end

  defp outcomes(name, clients, who, opts) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "link_signals_#{name}",
            files: [@file_],
            clients: clients,
            keep_alive: Keyword.keys(clients),
            checks: [:one_outcome]
          },
          opts
        )
      )

    assert (r.kind == :pass and r.exhaustive) or
             {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    for terminal <- r.terminals, into: MapSet.new() do
      {:ok, value} = Map.fetch!(terminal, who)
      value
    end
  end

  for action <- [:link, :unlink, :relink] do
    @tag :full
    test "local #{action} can lag behind registration but precedes a later message" do
      action = unquote(action)
      clients = [alice: {@fix, :change, [{:pid, :bob}, action]}, bob: {@fix, :inspect_link, []}]
      linked = unquote(action != :unlink)
      model = local(action, clients, :bob, true)
      assert model == MapSet.new([{:early, linked}, {true, linked}, {false, linked}])

      assert local(action, clients, :bob, false) ==
               MapSet.new([{:early, linked}, {linked, linked}])

      # Bob reads :ready and then his links. Alice registers after her
      # link/1 and unlink/1 have returned, which says nothing of whether
      # Bob has handled those signals: process_info(self(), links) handles
      # no signal of another process first (erl_bif_info.c,
      # pi_maybe_flush_signals: only when the caller may have signalled
      # itself), and whereis/1 none either. So Bob can read any state of
      # his links that a prefix of Alice's signals gives. Which one he reads
      # depends on a window of a few instructions, and all three outcomes of
      # each action were seen in 3 x 20000 runs (OTP 27, 28, 29), the one
      # the test is named after between 0 and 6 times in 20000: for :link
      # and :relink {false, true}, for :unlink {true, false} (the link has
      # arrived, the unlink has not).
      agree(model, real(clients, :bob), [{:early, linked}, {not linked, linked}])
    end
  end

  test "unlink after spawn_link leaves the child's half until delivery" do
    clients = [alice: {@fix, :unlink_child, []}]
    model = local(:spawn, clients, :alice, true)
    assert model == MapSet.new([{:early, false}, {true, false}, {false, false}])

    # 3 x 20000 runs showed {false, false} only: the new process starts
    # running after its parent has unlinked and registered, and handles the
    # unlink when it is scheduled in. The two others need the child to run
    # inside its parent's two calls. ERTS allows both: spawn_link makes
    # both halves of the link before the child runs (erl_process.c,
    # erl_create_process), unlink/1 only sends the child a signal
    # (bif.c unlink_1, erts_proc_sig_send_unlink) and returns, and the
    # child's whereis/1 and process_info(self(), links) wait for no signal
    # (see above). {:early, false}: the child reads :ready before the
    # parent has registered. {true, false}: it reads :ready, and its links
    # before it has handled the unlink.
    agree(model, real(clients, :alice), [{:early, false}, {true, false}])
  end

  @tag :full
  test "a local link can arrive after the process has exited" do
    clients = [alice: {@fix, :await_exit, [{:pid, :bob}]}, bob: {@fix, :finish, []}]

    model =
      outcomes(:exit, clients, :alice, %{
        async_signals: true,
        keep_alive: [:alice],
        expect_exit: [bob: :shutdown]
      })

    assert model == MapSet.new([:noproc, :shutdown])

    # 3 x 20000 runs showed :shutdown only. :noproc is Bob reading :ready
    # and exiting before he has handled Alice's link signal (the same
    # window as above): a link signal that an exiting process finds in its
    # queue is answered with noproc (erl_proc_sig_queue.c,
    # erts_proc_sig_handle_exit, case ERTS_SIG_Q_OP_LINK:
    # `ErtsProcExitContext pectxt = {c_p, am_noproc}`), and one that
    # arrives later too (bif.c link_opt: erts_proc_sig_send_link fails,
    # erts_proc_sig_send_link_exit(..., am_noproc, ...)).
    agree(model, real(clients, :alice, [:alice]), [:noproc])
  end

  # proc_lib:sync_start/2 calls unlink(Pid) before it kills a child whose
  # start timed out (kill_flush_EXIT/1) and before it returns an error
  # (flush_EXIT/1). A child that took its half of the link away and made
  # it again in init/1 has a link of two halves (sys.flk), which the
  # kernel's start did not take away: the caller got the child's exit.
  for {how, error} <- [hang: :timeout, stop: :refused, crash: :crashed] do
    @tag :full
    test "a start that gives no process leaves no link of halves either (#{how})" do
      clients = [alice: {Fix.LinkSignals.Start, :start, [unquote(how)]}]
      how = unquote(how)
      error = unquote(error)

      opts = %{
        clock: :quiet,
        bounds: %{max_spawns: 1, max_int: 200, max_call_timeouts: 1},
        expect_exit: [spawned1: :killed, spawned1: :refused, spawned1: :crashed]
      }

      for async <- [true, false] do
        model =
          outcomes("start_#{how}_#{async}", clients, :alice, Map.put(opts, :async_signals, async))

        assert model == MapSet.new([{{:error, error}, :nothing}])
        if async, do: agree(model, real(clients, :alice, [:alice], 40), [])
      end
    end
  end

  @tag :full
  test "a real exit with reason noconnection can end the next link", %{dir: dir} do
    clients = [
      alice: {@fix, :relink, [{:pid, :carol}]},
      bob: {@fix, :notify, [{:pid, :alice}, {:pid, :carol}]},
      carol: {@fix, :worker, []}
    ]

    model =
      outcomes(:relink_remote, clients, :alice, %{
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        keep_alive: [:alice, :bob],
        expect_exit: [carol: :noconnection]
      })

    assert model ==
             MapSet.new([{:none, :noproc}, {:none, :noconnection}, {:noconnection, :noproc}])

    real =
      for _ <- 1..5 do
        {{:ok, value}, {:ok, _}, _} =
          ThreeNodes.run(dir, @fix, [:relink_a, :notify_b, :worker_c], await: [:a, :b])

        value
      end

    # Three peers show {:noconnection, :noproc}: Carol's exit signal comes
    # straight from her node and is there before Bob's message, which
    # needs a DOWN to Bob's node first. {:none, :noproc} and the one the
    # test is named after, {:none, :noconnection}, need Bob's message to
    # be first, over another connection. ERTS allows it: signals of
    # different senders are not ordered. Then unlink/1 marks Alice's half
    # (bif.c unlink_1: elnk->unlinking = id), link/1 takes the mark away
    # and asks again (link_opt: `elnk->unlinking = 0`), and Carol's exit
    # signal, sent before her node heard of either, finds a half that is
    # not being unlinked and ends it with her reason
    # (erl_proc_sig_queue.c handle_exit_signal: only `elnk->unlinking`, or
    # a signal flagged ERTS_SIG_LNK_X_FLAG_CONNECTION_LOST from an older
    # connection, is dropped -- an exit whose reason is the atom
    # noconnection has no such flag). When it comes between the two calls
    # the half is marked and the signal is dropped: {:none, :noproc}.
    agree(model, Enum.frequencies(real), [{:none, :noproc}, {:none, :noconnection}])
  end

  for how <- [:monitor, :link] do
    @tag :full
    test "an exit with reason noconnection follows the last send (#{how})" do
      scenario =
        Scenario.new(%{
          name: "link_signals_#{unquote(how)}",
          files: [@file_],
          clients: [
            alice: {@fix, :watch, [{:pid, :bob}, {:pid, :carol}, unquote(how)]},
            bob: {@fix, :last, [{:pid, :alice}]},
            carol: {@fix, :first, []}
          ],
          nodes: [left: [:alice, :carol], right: [:bob]],
          registered: [:carol],
          keep_alive: [:alice, :carol],
          expect_exit: [bob: :noconnection],
          checks: [:one_outcome]
        })

      r = Check.run(scenario)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [%{alice: {:ok, {:over, :noconnection}}, carol: {:ok, :last}}] = r.terminals

      s = %{scenario | name: scenario.name <> "_replay", checks: [], finally: [{@fix, :missed}]}
      failure = Check.run(s)
      assert failure.property == "Fix.LinkSignals.missed/1", Check.format(failure)
      path = Path.join(failure.dir, "replay.exs")
      File.write!(path, Replay.script(failure, s))
      {out, status} = System.cmd("elixir", [Path.expand(path)], stderr_to_stdout: true)
      assert {status, List.last(String.split(out, "\n", trim: true))} == {0, "REPRODUCED"}, out
    end
  end

  test "repeated links to a dead pid bound pending noproc replies" do
    r =
      Check.run(%{
        name: "link_signals_repeated",
        files: [@file_],
        clients: [alice: {@fix, :repeated_links, []}],
        async_signals: true,
        bounds: %{max_mailbox: 1}
      })

    assert r.kind == :inconclusive and r.reason =~ "mailbox bound exceeded at alice",
           Check.format(r)

    # (with room for the answers the model has one outcome, the BEAM's)
    clients = [alice: {@fix, :repeated_links, []}]
    model = outcomes(:repeated_room, clients, :alice, %{async_signals: true})
    assert model == MapSet.new([:ok])
    agree(model, real(clients, :alice), [])
  end
end
