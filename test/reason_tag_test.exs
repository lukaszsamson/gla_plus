defmodule GlaPlus.ReasonTagTest do
  # A helper outside a cycle of calls has the reply tag back only as the
  # exit reason of a dead process. NoWaitCycle must keep the cycle open
  # until the helper has read the reason, and still report the cycle when
  # the helper then keeps the tag.
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  alias GlaPlus.{Check, Loader}
  @moduletag :tlc
  @moduletag :full
  @files ["test/fixtures/explicit_reply.ex", "test/fixtures/reason_tag.ex"]
  @compile {:no_warn_undefined, [Fix.ExplicitReply, Fix.ReasonTag]}

  setup_all do
    Enum.each(@files, &Loader.compile_file/1)
    :ok
  end

  defp model(how, answer, signals) do
    Check.run(%{
      name: "reason_tag_#{how}_#{answer}_#{signals}",
      files: @files,
      servers: [srva: {Fix.ExplicitReply, :now}, srvb: {Fix.ExplicitReply, :now}],
      clients: [
        alice: {Fix.ExplicitReply, :run, [{:pid, :srva}, {:pid, :srvb}, {:pid, :helper}]},
        helper: {Fix.ReasonTag, :help, [how, answer]}
      ],
      async_signals: signals,
      bounds: %{max_spawns: 2}
    })
  end

  # (what the processes that end write to the log is not of interest)
  defp beam(how, answer) do
    capture_log(fn ->
      {:ok, a} = GenServer.start(Fix.ExplicitReply, :now)
      {:ok, b} = GenServer.start(Fix.ExplicitReply, :now)
      helper = spawn(fn -> Fix.ReasonTag.help(how, answer) end)
      task = Task.async(Fix.ExplicitReply, :run, [a, b, helper])

      try do
        if answer do
          assert Task.await(task) == :done
        else
          await_cycle(a, b, helper, 500)
          assert Task.yield(task, 50) == nil
        end
      after
        Task.shutdown(task, :brutal_kill)
        for pid <- [a, b, helper], do: Process.exit(pid, :kill)
      end
    end)
  end

  # The first server is in its call with the second one's call unanswered
  # in its mailbox, and the helper has the tag of the first.
  defp await_cycle(a, b, helper, attempts) do
    {:dictionary, dict} = Process.info(helper, :dictionary)

    unless match?({^a, _}, dict[:held]) and
             match?({:messages, [{:"$gen_call", {^b, _}, :back}]}, Process.info(a, :messages)) do
      assert attempts > 0, "no cycle with the helper holding the tag"
      Process.sleep(5)
      await_cycle(a, b, helper, attempts - 1)
    end
  end

  # The caller of a start or a call reads the reason of the dead process
  # itself. Over a link the reason is on its way as an exit signal.
  for {how, signals} <- [
        {:exit, false},
        {:stop, false},
        {:start_link, :all},
        {:call, false},
        {:call, :all},
        {:link, :all},
        {:chain, false},
        {:chain, :all}
      ] do
    test "#{how}: the tag in an exit reason answers the call, async_signals: #{signals}" do
      beam(unquote(how), true)
      r = model(unquote(how), true, unquote(signals))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert Enum.map(r.stats.tlc_runs, &elem(&1, 0)) == ["MC", "wait"]
    end
  end

  for {how, signals} <- [{:stop, false}, {:call, false}, {:link, :all}, {:chain, false}] do
    test "#{how}: a helper that keeps the tag leaves the cycle, async_signals: #{signals}" do
      beam(unquote(how), false)
      r = model(unquote(how), false, unquote(signals))
      assert {r.kind, r.property} == {:counterexample, "NoWaitCycle"}, Check.format(r)
      # (found by the follow-up search, not before the helper has the tag)
      assert Enum.map(r.stats.tlc_runs, &elem(&1, 0)) == ["MC", "wait", "waits"]
    end
  end
end
