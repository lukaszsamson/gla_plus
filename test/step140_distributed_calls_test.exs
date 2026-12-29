defmodule GlaPlus.Step140DistributedCallsTest do
  @moduledoc """
  Distributed calls compared with the same program on two peers.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelBatch, ModelCase, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 300_000
  @fixture "test/fixtures/distributed_calls.ex"

  setup_all do
    dir =
      GlaPlus.Fuzz.Race.tmp_dir("gla_distributed_calls")

    :ok = TwoNodes.compile(dir, [@fixture])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir, invalid: ModelBatch.new()}
  end

  defp scenario(left, right) do
    %{
      name: "distributed_calls_#{left}",
      files: [@fixture],
      nodes: [left: [:alice], right: [:bob]],
      clients: [
        alice: {Fix.DistributedCalls, left, [{:pid, :bob}]},
        bob: {Fix.DistributedCalls, right, [{:pid, :alice}]}
      ],
      keep_alive: [:alice, :bob],
      checks: [:one_outcome, :no_stray_messages, :no_leftover_monitors, :no_leftover_timers]
    }
  end

  defp outcomes(r), do: Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob}))

  # Keep timeouts and sleeps separate from TLC. In the other examples
  # all the nodes need is the fixture already compiled in setup_all.
  defp compare(scenario, trials) do
    if scenario[:clock] do
      {Check.run(scenario), trials.()}
    else
      ModelCase.with_peers(fn -> Check.run(scenario) end, trials)
    end
  end

  defp same(dir, left, right, {a, b}, opts \\ []) do
    {r, real} =
      compare(Map.merge(scenario(left, right), Map.new(opts)), fn ->
        TwoNodes.run(dir, Fix.DistributedCalls, left, right, Keyword.take(opts, [:auto_connect]))
      end)

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    expected = {{:ok, a}, {:ok, b}}
    assert outcomes(r) == [expected]
    assert real == expected
  end

  for {function, expected} <- [
        remote: {:right, :left, :left, false},
        local: {:left, :left, :left, true},
        closure: {:right, false},
        async_request: :right,
        checked: {:response, {:right, :left, :left, false}},
        mixed: [throw: :no, ok: :yes],
        many: [ok: {:right, :left, :left, false}, ok: {:left, :left, :left, true}],
        thrown: :rejected,
        raised: :broken,
        fail: :failed,
        cut: :noconnection,
        cast: :right
      ] do
    @tag :full
    test ":erpc #{function}", %{dir: dir} do
      same(dir, unquote(function), :idle, {unquote(Macro.escape(expected)), :ok})
    end
  end

  @tag :full
  test "a multicall keeps a completed result when the other worker times out", %{dir: dir} do
    same(dir, :deadline, :idle, {[ok: :yes, error: {:erpc, :timeout}], :ok},
      clock: :quiet,
      bounds: %{max_int: 100}
    )
  end

  @tag :full
  test "halting the destination before or after the spawn reports noconnection", %{dir: dir} do
    {r, real} =
      compare(scenario(:stopped, :park), fn ->
        TwoNodes.run(dir, Fix.DistributedCalls, :stopped, :park)
      end)

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    expected = {{:ok, :noconnection}, {:exit, :"$nodedown"}}
    assert outcomes(r) == [expected]
    assert real == expected
  end

  @tag :full
  test "the request follows the monitor over a connection being established", %{dir: dir} do
    same(dir, :reconnect, :serve, {{[right: :right], []}, :ok})
  end

  test "a disconnected name is a bad node", %{dir: dir} do
    same(dir, :disconnected, :idle, {{[], [:right]}, :ok}, auto_connect: false)
  end

  @tag :full
  test "the first server can wait for the second request", %{dir: dir} do
    same(dir, :barrier, :serve, {{[left: false, right: true], []}, :ok}, bounds: %{max_spawns: 2})
  end

  if String.to_integer(System.otp_release()) >= 28 do
    @tag :full
    test "always_spawn forces a local worker", %{dir: dir} do
      same(dir, :forced, :idle, {false, :ok})
    end
  end

  @tag :full
  test "a finite local call starts a worker", %{dir: dir} do
    same(dir, :local_worker, :idle, {false, :ok}, clock: :quiet, bounds: %{max_int: 100})
  end

  @tag :full
  test ":erpc to a disconnected peer", %{dir: dir} do
    same(dir, :apart, :idle, {:noconnection, :ok}, auto_connect: false)
  end

  @tag :full
  test "the worker continues after the caller times out", %{dir: dir} do
    same(dir, :late, :idle, {:late, :ok}, clock: :quiet, bounds: %{max_int: 100})
  end

  @tag :full
  test "replies keep the requested order", %{dir: dir} do
    same(dir, :both, :serve, {{[right: :right, left: :left], []}, :ok}, bounds: %{max_spawns: 2})
  end

  @tag :full
  test "the default nodes include the missing local server", %{dir: dir} do
    same(dir, :partial, :serve, {{[right: :right], [:left]}, :ok}, bounds: %{max_spawns: 1})
  end

  @tag :full
  test "a missing name is a bad node", %{dir: dir} do
    same(dir, :missing, :idle, {{[], [:right]}, :ok})
  end

  @tag :full
  test "timeout closes the reply alias", %{dir: dir} do
    same(dir, :timeout, :serve, {{{[], [:right]}, :right}, :ok},
      clock: :quiet,
      bounds: %{max_spawns: 1, max_int: 100, max_timer_fires: 1}
    )
  end

  # ---- the worker of an :erpc call (erpc:execute_call/4, execute_cast/3)

  @quiet [clock: :quiet, bounds: %{max_int: 5000, max_spawns: 2}]

  # (a function with more arguments than the other pid: the real nodes run
  # a function of arity 1, so the fixture's wrapper is made here)
  defp same_with(dir, left, extra, expected, opts) do
    s = scenario(left, :idle)

    clients = [
      alice: {Fix.DistributedCalls, left, [{:pid, :bob} | extra]},
      bob: {Fix.DistributedCalls, :idle, [{:pid, :alice}]}
    ]

    scenario =
      Map.merge(
        %{s | clients: clients, name: s.name <> "_" <> Enum.join(extra, "_")},
        Map.new(Keyword.delete(opts, :vacuous))
      )

    {r, real} = compare(scenario, fn -> on_nodes(dir, left, extra) end)

    # (where a process ends with the worker's reason in every run, no run
    # is without an abnormal exit: there is no pass, and the outcomes are
    # those of every run all the same)
    if opts[:vacuous] do
      assert r.terminals != nil and r.kind == :inconclusive and r.reason =~ "vacuous",
             Check.format(r)
    else
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    assert outcomes(r) == [{{:ok, expected}, {:ok, :ok}}]

    assert Enum.uniq(real) == [{{:ok, expected}, {:ok, :ok}}]
  end

  defp on_nodes(dir, left, extra) do
    ModelCase.peer_trials(3, fn ->
      TwoNodes.run(dir, Fix.DistributedCalls.Wrap, wrap(left, extra), :idle)
    end)
  end

  defp wrap(left, extra), do: :"#{left}_#{Enum.join(extra, "_")}"

  for {how, expected} <- [
        call: :gone,
        call_timeout: :gone,
        mfa: :gone,
        send_request: :gone,
        multicall: :gone,
        local_timeout: :gone,
        # (the caller runs the job: nothing ends)
        local: :alive,
        multicall_local: :alive,
        # (a cast's worker ends normally)
        cast: :alive
      ] do
    if how not in [:multicall_local], do: @tag(:full)

    test "a process linked to the worker of :erpc #{how} is #{expected} afterwards", %{dir: dir} do
      same_with(
        dir,
        :linked,
        [unquote(how)],
        unquote(expected),
        @quiet ++ [allow_crash: true, vacuous: unquote(expected == :gone)]
      )
    end
  end

  @tag :full
  test "a server started with start_link in an :erpc call ends with the worker", %{dir: dir} do
    r =
      Check.run(
        Map.merge(scenario(:linked_server, :idle), Map.new(@quiet ++ [allow_crash: true]))
      )

    assert r.terminals != nil and r.kind == :inconclusive and r.reason =~ "vacuous",
           Check.format(r)

    expected = {{:ok, :gone}, {:ok, :ok}}
    assert outcomes(r) == [expected]
    assert TwoNodes.run(dir, Fix.DistributedCalls, :linked_server, :idle) == expected
  end

  @tag :full
  test "the check finds the call to a server that an :erpc call started with start_link", %{
    dir: dir
  } do
    r = Check.run(Map.merge(scenario(:use_linked_server, :idle), Map.new(@quiet)))
    assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)

    assert {{:exit, {reason, {GenServer, :call, [_, :where, 5000]}}}, {:ok, :ok}} =
             TwoNodes.run(dir, Fix.DistributedCalls, :use_linked_server, :idle)

    assert reason == :noproc or match?({ref, :return, {:ok, _}} when is_reference(ref), reason)
  end

  for {how, expected} <- [
        return: {:value, {:return, :value}},
        throw: {{:thrown, :ball}, {:throw, :ball}},
        exit: {{:exited, :left}, {:exit, :left}},
        error: {{:raised, :broken}, {:error, :broken}}
      ] do
    @tag :full
    test "a trapping process linked to an :erpc worker reads the result (#{how})", %{dir: dir} do
      same_with(dir, :trapped, [unquote(how)], unquote(Macro.escape(expected)), @quiet)
    end
  end

  for {how, expected} <- [
        send_request: {{:return, :done}, :done},
        cast: {:normal, :ok},
        cast_error: {{:cast_error, :broken}, :ok}
      ] do
    @tag :full
    test "an ordinary monitor of an :erpc worker reads its exit reason (#{how})", %{dir: dir} do
      same_with(dir, :watched, [unquote(how)], unquote(Macro.escape(expected)),
        bounds: %{max_spawns: 1},
        allow_crash: unquote(how == :cast_error),
        vacuous: unquote(how == :cast_error)
      )
    end
  end

  # ---- what stays in the mailbox (gen_server:mc_recv_tmo, erpc:mcall_abandon)

  @tag :full
  test "a multi_call that times out leaves the tagged message of a server that answered and ended",
       %{dir: dir} do
    same(
      dir,
      :leftover,
      :serve,
      {{{[left: :bye], [:right]}, {:tagged, :left, :normal}, :none}, :ok},
      clock: :quiet,
      bounds: %{max_spawns: 2, max_int: 200, max_timer_fires: 1},
      checks: [:one_outcome]
    )
  end

  @tag :full
  test "a multi_call that does not time out flushes the monitor of a reply", %{dir: dir} do
    same(dir, :no_leftover, :idle, {{{[left: :bye], []}, :none}, :ok},
      clock: :quiet,
      bounds: %{max_spawns: 1, max_int: 200, max_timer_fires: 1}
    )
  end

  @tag :full
  test "an :erpc multicall that times out leaves nothing", %{dir: dir} do
    same(
      dir,
      :erpc_leftover,
      :idle,
      {{[error: {:erpc, :timeout}, error: {:erpc, :timeout}], :none}, :ok},
      clock: :quiet,
      bounds: %{max_spawns: 2, max_int: 200}
    )

    same(
      dir,
      :erpc_one_late,
      :idle,
      {{[ok: {:worker, {:pid, 1}}, error: {:erpc, :timeout}], {:other, {:worker, {:pid, 1}}},
        :none}, :ok},
      clock: :quiet,
      bounds: %{max_spawns: 2, max_int: 200},
      checks: [:one_outcome]
    )
  end

  # ---- something fails in the middle of a multi_call

  for how <- [:cut, :kill, :stop] do
    @tag :full
    test "a multi_call whose server is lost meanwhile (#{how}) has a bad node", %{dir: dir} do
      how = unquote(how)
      right = if how in [:stop], do: :serve_and_park, else: :serve
      s = scenario(:interrupted, right)

      clients = [
        alice: {Fix.DistributedCalls, :interrupted, [{:pid, :bob}, how]},
        bob: {Fix.DistributedCalls, right, [{:pid, :alice}]}
      ]

      scenario =
        Map.merge(%{s | clients: clients, name: "distributed_calls_interrupted_#{how}"}, %{
          bounds: %{max_spawns: 2},
          expect_exit: if(how in [:kill], do: [spawned1: :killed], else: []),
          checks: [:one_outcome]
        })

      {r, real} =
        compare(scenario, fn ->
          TwoNodes.run(dir, Fix.DistributedCalls.Wrap, :"interrupted_#{how}", right)
        end)

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      bob = if how in [:stop], do: {:exit, :"$nodedown"}, else: {:ok, :ok}
      expected = {{:ok, {{[], [:right]}, :none}}, bob}
      assert outcomes(r) == [expected]

      assert real == expected
    end
  end

  @tag :full
  test "a server that cuts the link and answers: a bad node, and the reply is lost or late",
       %{dir: dir} do
    r =
      Check.run(
        Map.merge(scenario(:cut_by_server, :serve), %{
          checks: [:one_outcome],
          clock: :quiet,
          bounds: %{max_spawns: 1, max_int: 500}
        })
      )

    assert (r.kind == :pass and r.exhaustive) or
             {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    model = outcomes(r)

    real =
      ModelCase.peer_trials(3, fn ->
        TwoNodes.run(dir, Fix.DistributedCalls, :cut_by_server, :serve)
      end)

    assert Enum.all?(real, &(&1 in model)), inspect({real, model})
    # (the monitor's noconnection is the node's own, and comes before a
    # reply that needs a new link)
    assert {{:ok, {{[], [:right]}, false}}, {:ok, :ok}} in real
  end

  @tag :full
  test "an :erpc multicall whose jobs cut the link", %{dir: dir} do
    same(
      dir,
      :erpc_cut,
      :idle,
      {[error: {:erpc, :noconnection}, error: {:erpc, :noconnection}], :ok},
      bounds: %{max_spawns: 2}
    )
  end

  @tag :full
  test "the check finds the program that takes every node of a multi_call for answering",
       %{dir: dir} do
    r =
      Check.run(
        Map.merge(scenario(:all_answer, :serve), %{
          bounds: %{max_spawns: 2},
          expect_exit: [spawned1: :killed]
        })
      )

    assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)

    assert {{:error, {:badmatch, {[], [:right]}}}, {:ok, :ok}} =
             TwoNodes.run(dir, Fix.DistributedCalls, :all_answer, :serve)
  end

  @tag :full
  test "the check finds the program that takes every :erpc worker for answering in time",
       %{dir: dir} do
    r = Check.run(Map.merge(scenario(:everyone_in_time, :idle), Map.new(@quiet)))
    assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)

    assert {{:error, {:badmatch, [ok: :yes, error: {:erpc, :timeout}]}}, {:ok, :ok}} =
             TwoNodes.run(dir, Fix.DistributedCalls, :everyone_in_time, :idle)
  end

  # ---- a reply to an alias that is closed

  @tag :full
  test "GenServer.reply to the closed alias of a multi_call still makes the link again",
       %{dir: dir} do
    opts = [
      clock: :quiet,
      bounds: %{max_int: 1000, max_spawns: 1, max_timer_fires: 1},
      checks: [:one_outcome]
    ]

    same(dir, :give_up_and_cut, :late_reply, {{{[], [:right]}, true, :none}, :answered}, opts)
    # (and nothing makes it when the server does not answer)
    same(
      dir,
      :give_up_and_cut,
      :no_reply,
      {{{[], [:right]}, false, :none}, :deferred},
      opts
    )
  end

  # ---- module, function and arguments of an :erpc call

  for how <- [:call, :multicall, :send_request] do
    @tag :full
    test "module, function and arguments of :erpc #{how} are computed once, in the caller",
         %{dir: dir} do
      how = unquote(how)
      result = if how in [:multicall], do: [ok: {1, :right}, ok: {1, :right}], else: {1, :right}

      notes =
        if how in [:multicall],
          do: [:module, :function, :arg],
          else: [:node, :module, :function, :arg]

      same_with(dir, :computed, [how], {result, notes, []}, bounds: %{max_spawns: 3})
    end
  end

  @invalid for op <- [:call, :call_timeout, :cast, :send_request, :multicall, :multicall_timeout],
               what <- [:module, :function, :args],
               do: {op, what}

  # All these calls must return the same answer. Keep :one_outcome and
  # require a finished run for every choice, even when the answers agree.
  defp invalid_calls do
    s = scenario(:invalid, :idle)
    alice = {Fix.InvalidCalls, :run, [{:pid, :bob}, @invalid]}

    covers =
      for {op, what} = choice <- @invalid do
        {wrap(:invalid, [op, what]), {Fix.InvalidCalls, :rejected, [choice]}}
      end

    Check.run(
      Map.merge(s, %{
        files: s.files ++ ["test/fixtures/invalid_calls.ex"],
        clients: Keyword.replace!(s.clients, :alice, alice),
        clock: :quiet,
        bounds: %{max_int: 1000, max_spawns: 1},
        cover_finally: covers,
        observe: {Fix.InvalidCalls, :results}
      })
    )
  end

  for {op, what} <- @invalid do
    @tag :full
    test ":erpc #{op} with an invalid #{what} is badarg in the caller", %{
      dir: dir,
      invalid: table
    } do
      extra = [unquote(op), unquote(what)]
      r = ModelBatch.fetch(table, :invalid, &invalid_calls/0)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert outcomes(r) == [{{:ok, :badarg}, {:ok, :ok}}]
      key = wrap(:invalid, extra)
      assert Enum.any?(r.cover, &(&1.name == key and &1.status == :reached))
      assert Enum.uniq(on_nodes(dir, :invalid, extra)) == [{{:ok, :badarg}, {:ok, :ok}}]
    end
  end
end
