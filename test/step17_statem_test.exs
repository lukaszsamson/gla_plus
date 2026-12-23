defmodule GlaPlus.Step17StatemTest do
  @moduledoc """
  gen_statem: both callback modes, replies, postponed events, next_event,
  state timeouts, zero timeouts, stop_and_reply. The model's outcomes are
  asserted exactly and must contain what the BEAM does.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Fix.StatemClient, Fix.Door, Fix.Light]}

  setup_all do
    Loader.compile_file("test/fixtures/statem.ex")
    :ok
  end

  defp check(name, statem, clients) do
    Check.run(%{
      name: "statem_#{name}",
      files: ["test/fixtures/statem.ex"],
      statems: [fsm: statem],
      clients: for({c, fun} <- clients, do: {c, {Fix.StatemClient, fun, [{:pid, :fsm}]}}),
      bounds: %{max_mailbox: 4, min_int: 0, max_int: 2000, max_timer_fires: 1},
      props: "scenarios/results_props.tla",
      observe: true
    })
  end

  defp model(name, statem, clients) do
    r = check(name, statem, clients)
    assert r.kind == :pass, Check.format(r)

    for obs <- r.terminals do
      for {c, _} <- clients do
        ["ok", v] = Value.get(obs, {:mv, "#{c}"})
        Value.to_elixir(v)
      end
    end
    |> Enum.sort()
  end

  defp beam({mod, arg}, clients) do
    for _ <- 1..30, uniq: true do
      {:ok, sm} = :gen_statem.start(mod, arg, [])
      tasks = for {_c, fun} <- clients, do: Task.async(Fix.StatemClient, fun, [sm])
      results = Enum.map(tasks, &Task.await/1)
      if Process.alive?(sm), do: :gen_statem.stop(sm)
      results
    end
  end

  for {name, statem, clients, expected, what} <- [
        {"door_script", {Fix.Door, 42}, [c1: :unlock_and_enter],
         [[{{:error, :wrong_code}, :ok, :entered, {:open, 1}}]],
         "state functions: replies and a state change"},
        {"door_postpone", {Fix.Door, 42}, [c1: :enter, c2: :unlock], [[:entered, :ok]],
         "a postponed call is answered once another client changes the state"},
        {"door_order", {Fix.Door, 42}, [c1: :lock_race], [[locked: 1]],
         "a cast and a call from one sender are handled in order"},
        {"light_timeout", {Fix.Light, nil}, [c1: :on_and_look],
         [[off: [:on, :auto_off]], [on: [:on]]],
         "handle_event: the state timeout fires before the question, or not yet"},
        {"light_events", {Fix.Light, nil}, [c1: :blink],
         [[off: [{:blink, :off}, :blinked, {:info, :hello}, :poke, :echo]]],
         "next_event before queued messages; a zero timeout is an event at once"},
        {"light_stop", {Fix.Light, nil}, [c1: :stop], [[bye: false]], "stop_and_reply"}
      ] do
    if name not in ["door_script"], do: @tag(:full)

    test "#{name}: #{what}" do
      outcomes = model(unquote(name), unquote(Macro.escape(statem)), unquote(clients))
      assert outcomes == unquote(Macro.escape(expected))

      seen = beam(unquote(Macro.escape(statem)), unquote(clients))
      assert seen -- outcomes == [], "the BEAM showed #{inspect(seen -- outcomes)}"
    end
  end

  test "a call that stays postponed is a deadlock, shown with the postponing clause" do
    r = check("door_stuck", {Fix.Door, 42}, c1: :enter)
    assert r.kind == :counterexample and r.property == "Deadlock"
    assert Enum.any?(r.trace, &(&1.text =~ ":postpone"))
  end
end
