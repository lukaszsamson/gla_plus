defmodule GlaPlus.Step203AnsweredTest do
  @moduledoc """
  `Laws.answered/1` request by request (step 203): the answer to a later call
  does not stand for an earlier one that never got its own. What the server
  owes whom is a variable of the model (priv/tla/GlaOwed.inc), so the small
  check and the one by views (step 201) ask the same.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, NotedSteps}

  @moduletag :tlc
  @moduletag timeout: 600_000
  @fix Fix.Answered203
  @compile {:no_warn_undefined, Fix.Answered203}

  setup do
    on_exit(fn -> Application.delete_env(:gla_plus, :liveness_states) end)
  end

  defp calls(who, requests), do: {who, {@fix, :calls, [{:pid, :server}, requests]}}
  # (with a process that never ends: a call that waits for ever is a deadlock
  # without one)
  defp tim, do: {:tim, {@fix, :ticker, []}}

  defp scenario(name, clients, opts) do
    callers = Keyword.get(opts, :callers, [:alice])

    Map.merge(
      %{
        name: "answered203_#{name}",
        files: ["test/fixtures/answered203.ex"],
        timeout: 200,
        servers: [server: {Fix.Answered203.Server, nil}],
        clients: clients,
        leads_to: Laws.answered(server: callers)
      },
      opts |> Keyword.delete(:callers) |> Map.new()
    )
  end

  defp small(scenario) do
    Application.put_env(:gla_plus, :liveness_states, 100_000)
    r = Check.run(scenario)
    refute List.keymember?(r.stats.tlc_runs, "live", 0)
    r
  end

  defp by_views(scenario) do
    Application.put_env(:gla_plus, :liveness_states, 2)
    r = Check.run(scenario)
    assert [{"MC", _}, {"live", _} | _] = r.stats.tlc_runs
    r
  end

  @once %{max_call_timeouts: 1}

  # {name, what the reason says, scenario}
  defp wrong(:times_out) do
    # the server answers, too late, and the next call in time
    {~r/alice made to server in step \d+, GenServer.call\(#PID<server>, :answer_after, 5\): it timed out in step \d+$/,
     scenario(
       "times_out",
       [calls(:alice, answer_after: 5, answer: :infinity)],
       keep_alive: [:alice],
       bounds: @once
     )}
  end

  defp wrong(:times_out_other) do
    # another process has its answer
    {~r/alice made to server in step \d+, GenServer.call\(#PID<server>, :answer_after, 5\): it timed out/,
     scenario(
       "times_out_other",
       [calls(:alice, answer_after: 5), calls(:bob, answer: :infinity)],
       callers: [:alice, :bob],
       keep_alive: [:alice],
       bounds: @once
     )}
  end

  defp wrong(:cut) do
    # the caller is told {:nodedown, _}, and the next call finds the server
    {~r/alice made to server in step \d+, GenServer.call\(#PID<server>, :cut, :infinity\): it ended without an answer in step \d+$/,
     scenario(
       "cut",
       [calls(:alice, cut: :infinity, answer: :infinity)],
       nodes: [left: [:alice], right: [:server]],
       keep_alive: [:alice]
     )}
  end

  defp wrong(:cut_only) do
    # (the link goes in the step in which the server takes the call)
    {~r/alice made to server in step \d+, GenServer.call\(#PID<server>, :cut, :infinity\): it ended without/,
     scenario(
       "cut_only",
       [calls(:alice, cut: :infinity)],
       nodes: [left: [:alice], right: [:server]],
       keep_alive: [:alice]
     )}
  end

  defp wrong(:dropped) do
    {~r/alice made to server in step \d+, GenServer.call\(#PID<server>, :drop, :infinity\): alice waits in it for ever$/,
     scenario(
       "dropped",
       [calls(:alice, drop: :infinity), calls(:bob, answer: :infinity), tim()],
       callers: [:alice, :bob]
     )}
  end

  defp wrong(:dropped_then_answered) do
    # (waits for ever or times out: TLC finds one of the two)
    {~r/alice made to server in step \d+, GenServer.call\(#PID<server>, :drop, 5\): /,
     scenario(
       "dropped_then_answered",
       [calls(:alice, drop: 5, answer: :infinity)],
       keep_alive: [:alice],
       bounds: @once
     )}
  end

  defp wrong(:wrong_from) do
    {~r/bob made to server in step \d+, GenServer.call\(#PID<server>, :release, :infinity\): bob waits in it for ever$/,
     scenario(
       "wrong_from",
       [calls(:alice, hold: :infinity), calls(:bob, release: :infinity), tim()],
       callers: [:bob]
     )}
  end

  defp wrong(:server_ends) do
    # it took the call, and nobody else can answer it
    {~r/alice made to server in step \d+, GenServer.call\(#PID<server>, :stop, :infinity\): it ended without an answer/,
     scenario("server_ends", [calls(:alice, stop: :infinity)], keep_alive: [:alice])}
  end

  @wrong [
    :times_out,
    :times_out_other,
    :cut,
    :cut_only,
    :dropped,
    :dropped_then_answered,
    :wrong_from,
    :server_ends
  ]

  defp right(:all_answered) do
    scenario(
      "all_answered",
      [calls(:alice, answer: :infinity, answer_after: :infinity), calls(:bob, answer: :infinity)],
      callers: [:alice, :bob],
      keep_alive: [:alice, :bob]
    )
  end

  defp right(:answered_last) do
    # two callers whose calls overlap; an answer comes after those to other calls
    scenario(
      "answered_last",
      [
        calls(:alice, answer_last: :infinity, answer: :infinity),
        calls(:bob, answer: :infinity, answer_last: :infinity)
      ],
      callers: [:alice, :bob],
      keep_alive: [:alice, :bob]
    )
  end

  defp right(:other_process_answers) do
    scenario(
      "other_process_answers",
      [
        calls(:alice, [{{:pass_to, {:pid, :helper}}, :infinity}, {:answer, :infinity}]),
        helper: {@fix, :helper, []}
      ],
      keep_alive: [:alice]
    )
  end

  defp right(:machine) do
    scenario(
      "machine",
      [alice: {@fix, :enter, [{:pid, :server}]}, bob: {@fix, :open, [{:pid, :server}]}],
      servers: [],
      statems: [server: {Fix.Answered203.Machine, nil}],
      keep_alive: [:alice]
    )
  end

  defp right(:server_ends_before) do
    # The request is still in the mailbox when the server ends, or finds no
    # server: it was not taken, and the law says nothing of it.
    scenario(
      "server_ends_before",
      [calls(:alice, answer: :infinity), calls(:bob, stop: :infinity)],
      keep_alive: [:alice]
    )
  end

  defp right(:caller_ends) do
    # after a call that timed out: nobody waits for anything any more
    scenario("caller_ends", [calls(:alice, answer_after: 5, answer: :infinity)], bounds: @once)
  end

  @right [
    :all_answered,
    :answered_last,
    :other_process_answers,
    :machine,
    :server_ends_before,
    :caller_ends
  ]

  defp fails(r, reason) do
    assert r.kind == :counterexample, Check.format(r)
    assert %{kind: :leads_to, function: :call_taken, args: [:server, _]} = r.violated
    assert r.reason =~ reason
    # (no field of the check gets into the report)
    refute Check.format(r) =~ "gla_owed"
    r
  end

  describe "a request without an answer" do
    for name <- @wrong do
      if name not in [:times_out, :dropped_then_answered, :server_ends], do: @tag(:full)

      test "#{name}" do
        {reason, scenario} = wrong(unquote(name))
        fails(small(scenario), reason)
      end

      @tag :full
      test "#{name}, by views" do
        {reason, scenario} = wrong(unquote(name))
        fails(by_views(scenario), reason)
      end
    end

    @tag :full
    test "in a run that never ends, by both checks" do
      {reason, scenario} = wrong(:times_out)

      scenario = %{
        scenario
        | name: "answered203_never_ends",
          clients: scenario.clients ++ [tim()]
      }

      for check <- [&small/1, &by_views/1] do
        r = fails(check.(scenario), ~r/a run that never ends/)
        assert r.loop
        # (it is the call that timed out)
        assert r.reason =~ Regex.compile!(String.trim_trailing(Regex.source(reason), "$"))
      end
    end
  end

  describe "every request answered" do
    for name <- @right do
      if name in [:answered_last], do: @tag(:full)

      test "#{name}" do
        r = small(right(unquote(name)))
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      end

      @tag :full
      test "#{name}, by views" do
        r = by_views(right(unquote(name)))
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      end
    end
  end

  @tag :full
  test "the notes of the check by views agree with the kernel" do
    {_, scenario} = wrong(:times_out)
    assert {:ok, states} = NotedSteps.compare(scenario)
    assert states > 1
  end

  describe "on the BEAM" do
    defp server do
      GlaPlus.Loader.compile_file("test/fixtures/answered203.ex")
      start_supervised!(%{id: :server, start: {GenServer, :start_link, [@fix.Server, nil]}})
    end

    @tag tlc: false
    test "the call times out, the later one is answered, and the late answer goes to nobody" do
      server = server()
      assert @fix.calls(server, drop: 20, answer: 5_000) == [:timeout, :yes]

      :sys.suspend(server)
      assert @fix.calls(server, answer_after: 20) == [:timeout]
      :sys.resume(server)
      assert @fix.calls(server, answer: 5_000) == [:yes]
      refute_received _
    end

    @tag tlc: false
    test "one process waits while another has its answer" do
      server = server()
      alice = Task.async(fn -> @fix.calls(server, drop: :infinity) end)
      # (the server has taken it)
      :sys.get_state(server)
      assert @fix.calls(server, answer: 5_000) == [:yes]
      assert Task.yield(alice, 100) == nil
      Task.shutdown(alice, :brutal_kill)
    end
  end
end
