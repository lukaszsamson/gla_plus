defmodule GlaPlus.Step16ReceiveTest do
  @moduledoc """
  `receive` in ordinary process code: selective matching, guards, pinned
  variables, `after`, with monitors and timers. The model's set of outcomes
  is asserted exactly and must contain what the BEAM does.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Fix.Receiver, Fix.Echo]}

  setup_all do
    Loader.compile_file("test/fixtures/receive.ex")
    :ok
  end

  defp check(name, fun, args, bounds \\ %{}) do
    Check.run(%{
      name: name,
      files: ["test/fixtures/receive.ex"],
      servers: [echo: {Fix.Echo, nil}],
      clients: [
        c1:
          {Fix.Receiver, fun,
           Enum.map(args, fn
             :echo -> {:pid, :echo}
             x -> x
           end)}
      ],
      bounds: Map.merge(%{max_mailbox: 5, min_int: 0, max_int: 200, max_timer_fires: 1}, bounds),
      props: "scenarios/results_props.tla",
      observe: true,
      allow_crash: true
    })
  end

  defp model(name, fun, args) do
    r = check(name, fun, args)
    assert r.kind == :pass or r.reason =~ "vacuous", Check.format(r)

    for obs <- r.terminals do
      ["ok", v] = Value.get(obs, {:mv, "c1"})
      Value.to_elixir(v)
    end
    |> Enum.sort()
  end

  defp beam(fun, args) do
    for _ <- 1..30, uniq: true do
      Task.await(
        Task.async(fn ->
          {:ok, echo} = GenServer.start(Fix.Echo, nil)

          result =
            apply(
              Fix.Receiver,
              fun,
              Enum.map(args, fn
                :echo -> echo
                x -> x
              end)
            )

          if Process.alive?(echo), do: GenServer.stop(echo)
          result
        end)
      )
    end
  end

  for {fun, args, expected, what} <- [
        {:first, [:echo], [:a], "the oldest message"},
        {:selective, [:echo], [{1, :noise}], "a later message is taken, the earlier one stays"},
        {:guarded, [:echo], [{5, :mine}], "guards and a pinned reference"},
        {:with_timeout, [:echo], [:gave_up, :got_it], "after: the message or the timeout"},
        {:poll, [], [:empty], "after 0 on an empty mailbox"},
        {:monitored, [:echo, false], [:answered], "an answer before any DOWN"},
        {:monitored, [:echo, true], [{:down, :boom}], "the DOWN message of a monitor"},
        {:sleepy, [], [{:woke, true}], "a timer the process set for itself"}
      ] do
    if {fun, args} != {:selective, [:echo]}, do: @tag(:full)

    test "#{fun}#{inspect(args)}: #{what}" do
      name = "receive_#{unquote(fun)}_#{:erlang.phash2(unquote(args))}"
      outcomes = model(name, unquote(fun), unquote(args))
      assert outcomes == unquote(Macro.escape(expected))

      seen = beam(unquote(fun), unquote(args))
      assert seen -- outcomes == [], "the BEAM showed #{inspect(seen -- outcomes)}"
    end
  end

  test "a receive that nothing can satisfy is reported as a deadlock" do
    r = check("receive_stuck", :stuck, [])
    assert r.kind == :counterexample
    assert r.property == "Deadlock"
    assert Enum.any?(r.trace, &(&1.text =~ "waits in receive"))
  end

  test "waiting for a timer beyond the budget is a limit of the run, not a deadlock" do
    r = check("receive_budget", :sleepy, [], %{max_timer_fires: 0})
    refute r.kind == :counterexample, Check.format(r)
  end
end
