defmodule GlaPlus.Step214RepliesTest do
  @moduledoc """
  Calls that are answered by a plain send, replies to what is no pid, the end
  of a request, stops with a timeout or of the caller itself, and atoms that
  the model had a use for (test/fixtures/server_replies.ex; docs/STEP41.md,
  step 214). Every expectation is what the same function gives on the BEAM,
  here, in a fresh process.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelBatch}
  alias Fix.ServerReplies, as: Fix
  @compile {:no_warn_undefined, [Fix]}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000
  @fixture "test/fixtures/server_replies.ex"

  setup_all do
    Code.put_compiler_option(:ignore_module_conflict, true)
    GlaPlus.Loader.compile_file(@fixture)
    {:ok, batches: ModelBatch.new()}
  end

  # (allow_crash: a gen_statem that ends of an action)
  @scenario %{
    name: "server_replies",
    files: [@fixture],
    keep_alive: [:c1],
    allow_crash: true,
    clock: :quiet,
    bounds: %{
      max_mailbox: 8,
      min_int: -1,
      max_int: 5000,
      max_spawns: 3,
      max_stack: 60,
      max_call_timeouts: 1
    }
  }

  # (exit signals do not reach the test: whoever is left has no links)
  defp beam(fun, args), do: Task.await(Task.async(Fix, fun, args), 10_000)

  @froms [:nobody, nil, :string, :integer, :ref, :me, :me_here, :nobody_here, :nowhere] ++
           [:alias, :alias_pid, :tag_alias, :tag_alias_name, :tag_alias_other, :tag_alias_nested] ++
           [:tag_gone, :pid, :atom, :triple, :one, :list]
  @selves [
            :terminate2,
            :terminate3,
            :terminate_infinity,
            :erl1,
            :erl3,
            :sm1,
            :sm3,
            :stop1,
            :stop3
          ] ++
            [:agent, :supervisor, :erl_calling_self, :calling_self]
  @atoms [
    :"$none",
    :"$unborn",
    :"$keep",
    :"$timeout",
    :"$fun",
    :"$nodedown",
    :"$gla_via",
    :"$undefined"
  ]

  test "the tables are the fixture's" do
    assert @froms == Fix.froms()
    assert @selves == Fix.self_stops()
  end

  @first [
    bare_call: [:call, 5000, :pid],
    bare_call: [:call, :infinity, :pid],
    reply_to: [:reply, :nobody],
    reply_to: [:reply, :string],
    request_late: [:answered],
    request_messages: [:receive_timeout],
    stop_busy: [:terminate],
    self_stop: [:terminate2]
  ]

  @rest for(
          api <- [:call, :erl_call, :sm_call],
          time <- [:infinity, 5000],
          to <- [:pid, :alias],
          do: {:bare_call, [api, time, to]}
        ) ++
          for(
            api <- [:call, :erl_call],
            {time, more} <- [
              {:infinity, []},
              {5000, []},
              {:infinity, [:reply]},
              {:infinity, [:plain]},
              {5000, [:plain]},
              {:infinity, [:erl_reply, :plain]}
            ],
            do: {:server_call, [api, time, more]}
          ) ++
          [machine_call: [], third_call: [:infinity], third_call: [5000], late_call: []] ++
          for(
            api <- [:reply, :erl_reply, :sm_reply],
            kind <- @froms,
            do: {:reply_to, [api, kind]}
          ) ++
          for(kind <- @froms, do: {:reply_action, [kind]}) ++
          [request_twice: [:wait], request_twice: [:receive], request_dead: [], request_hand: []] ++
          for(
            how <- [:receive_timeout, :wait_timeout, :check, :demonitor, :unalias, :answered],
            do: {:request_late, [how]}
          ) ++
          for(
            how <- [:receive_timeout, :wait_timeout, :check, :demonitor, :answered],
            do: {:request_messages, [how]}
          ) ++
          for(how <- [:terminate, :terminate_now, :stop, :erl_stop], do: {:stop_busy, [how]}) ++
          for(how <- @selves, do: {:self_stop, [how]}) ++
          [terminate_timeouts: []] ++ for(atom <- @atoms, do: {:atom_result, [atom]})

  # (spread, so that no run of TLC has only cases that end in a crash: that
  # one would count as vacuous)
  @spread (@rest -- @first)
          |> Enum.with_index()
          |> Enum.sort_by(fn {_, i} -> {rem(i, 19), i} end)
          |> Enum.map(&elem(&1, 0))

  for group <- ModelBatch.tiered(@first ++ @spread, length(@first), 32),
      {i, fun, args} <- group do
    if i >= length(@first), do: @tag(:full)

    test "#{i} #{fun} #{inspect(args)}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun), unquote(Macro.escape(args)))

      {r, results} =
        ModelBatch.run(batches, @scenario, Fix, unquote(Macro.escape(group)), unquote(i))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert Enum.uniq(results) == [expected]
    end
  end

  # Group only cases with the same bounds and delivery mode. Calls in
  # the alias race have *two* expected ends, checked separately below.
  defp models(batches, cases, extra \\ %{}) do
    group = Enum.with_index(cases, fn {fun, args}, i -> {:"#{fun}_#{i}", fun, args} end)
    spec = Map.merge(@scenario, extra)

    Map.new(group, fn {id, fun, args} ->
      {r, results} = ModelBatch.run(batches, spec, Fix, group, id)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      {{fun, args}, results |> Enum.uniq() |> Enum.sort()}
    end)
  end

  # The alias of a call ends when the caller has taken the answer: what the
  # server sends through it right behind is there or is not.
  @tag :full
  test "a second answer through the alias of the call: a race", %{batches: batches} do
    cases =
      for api <- [:call, :erl_call],
          {more, n} <- [{[:reply], 1}, {[:alias], 1}, {[:erl_reply, :plain], 2}],
          do: {[api, 5000, more], n}

    results = models(batches, for({args, _} <- cases, do: {:server_call, args}))

    for {args, n} <- cases do
      outcomes = Map.fetch!(results, {:server_call, args})
      again = {[:alias | :ref], :again}

      assert outcomes == [
               by_hand: List.duplicate(again, n - 1),
               by_hand: List.duplicate(again, n)
             ]

      seen = Enum.uniq(for _ <- 1..50, do: beam(:server_call, args))
      assert seen -- outcomes == []
    end
  end

  @tag :full
  test "async_signals: a plain send that answers a call is on its way too", %{batches: batches} do
    calls = [[:call, 5000, :pid], [:call, 5000, :alias], [:erl_call, :infinity, :pid]]
    cases = for args <- calls, do: {:bare_call, args}
    results = models(batches, cases, %{async_signals: :all})

    for args <- calls do
      assert Map.fetch!(results, {:bare_call, args}) == [beam(:bare_call, args)]
    end
  end

  @spawns %{bounds: %{@scenario.bounds | max_spawns: 16}}
  @tag :full
  test "atoms with a dollar sign are names, states and messages like others", %{batches: batches} do
    results = models(batches, [atom_names: [], atom_values: []], @spawns)
    assert Map.fetch!(results, {:atom_names, []}) == [beam(:atom_names, [])]
    assert Map.fetch!(results, {:atom_values, []}) == [beam(:atom_values, [])]
  end

  # (a law sees the state as it is, and nil before there is one)
  test "a server whose state is :\"$none\"" do
    for {law, kind} <- [{:none_state?, :pass}, {:nil_state?, :counterexample}] do
      r =
        Check.run(%{
          name: "server_replies_#{kind}",
          files: [@fixture],
          servers: [srv: {Fix.Server, :"$none"}],
          clients: [c1: {Fix, :get, [{:pid, :srv}]}],
          keep_alive: [:c1],
          finally: [{Fix, law, []}]
        })

      assert r.kind == kind, Check.format(r)
    end
  end
end
