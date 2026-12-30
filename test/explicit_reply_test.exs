defmodule GlaPlus.ExplicitReplyTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias Fix.ExplicitReply, as: Fix
  @moduletag :tlc
  @moduletag :full
  @file_ "test/fixtures/explicit_reply.ex"
  @compile {:no_warn_undefined, [Fix]}

  setup_all do
    Loader.compile_file(@file_)
    :ok
  end

  defp model(mode, how, opts \\ []) do
    Check.run(
      Map.merge(
        %{
          name: "explicit_reply_#{mode}_#{how}",
          files: [@file_],
          servers: [srva: {Fix, :now}, srvb: {Fix, mode}],
          clients: [
            alice: {Fix, :run, [{:pid, :srva}, {:pid, :srvb}, {:pid, :helper}]},
            helper: {Fix, :help, [how]}
          ]
        },
        Map.new(opts)
      )
    )
  end

  defp beam(mode, how, choice \\ true) do
    {:ok, a} = GenServer.start(Fix, :now)
    {:ok, b} = GenServer.start(Fix, mode)

    helper =
      if how == :timer do
        {:ok, pid} = :gen_statem.start(Fix.Timer, nil, [])
        pid
      else
        spawn(fn ->
          Process.put(:gla_choices, [choice])
          Fix.help(how)
        end)
      end

    task = Task.async(Fix, :run, [a, b, helper])

    try do
      if choice do
        assert Task.await(task) == :done
      else
        # Both servers really are in a call, with the unanswered request
        # in the first server's mailbox and the tag still at the helper.
        await_cycle(a, b, helper, 500)
        assert Task.yield(task, 0) == nil
      end
    after
      Task.shutdown(task, :brutal_kill)
      for pid <- [a, b, helper], do: Process.exit(pid, :kill)
    end
  end

  defp await_cycle(a, b, helper, attempts) do
    {:dictionary, dict} = Process.info(helper, :dictionary)

    waiting =
      Enum.all?([a, b], fn pid ->
        {:current_stacktrace, stack} = Process.info(pid, :current_stacktrace)
        Enum.any?(stack, &match?({:gen, :do_call, _, _}, &1))
      end)

    unless waiting and match?({^a, _}, dict[:held]) and
             match?({:messages, [{:"$gen_call", {^b, _}, :back}]}, Process.info(a, :messages)) do
      assert attempts > 0, "servers did not block with the helper holding the tag"
      Process.sleep(5)
      await_cycle(a, b, helper, attempts - 1)
    end
  end

  test "a named timeout holds the tag in its name until the helper replies" do
    beam(:now, :timer)

    r =
      model(:now, :timer,
        clients: [alice: {Fix, :run, [{:pid, :srva}, {:pid, :srvb}, {:pid, :helper}]}],
        statems: [helper: {Fix.Timer, nil}],
        clock: :quiet
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end

  for {mode, how, signals} <- [
        {:now, :elixir, false},
        {:later, :otp, :all},
        {:now, :statem, :all}
      ] do
    test "#{how} answers the #{mode} call with async_signals: #{signals}" do
      beam(unquote(mode), unquote(how))
      r = model(unquote(mode), unquote(how), async_signals: unquote(signals))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert Enum.map(r.stats.tlc_runs, &elem(&1, 0)) == ["MC", "wait"]
    end
  end

  for mode <- [:now, :later] do
    test "an unanswered #{mode} call beside a runnable helper is still a cycle" do
      beam(unquote(mode), :sometimes)
      beam(unquote(mode), :sometimes, false)
      r = model(unquote(mode), :sometimes)
      assert {r.kind, r.property} == {:counterexample, "NoWaitCycle"}, Check.format(r)
      assert Enum.any?(r.trace, &(&1.proc == "helper" and &1.text =~ "false"))
    end
  end

  test "an explicit skip still wins" do
    r = model(:now, :sometimes, skip_generic: ["NoWaitCycle"])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    refute File.read!(Path.join(r.dir, "MC.cfg")) =~ "NoWaitCycle"
  end
end
