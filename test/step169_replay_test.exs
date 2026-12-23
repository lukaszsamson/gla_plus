defmodule GlaPlus.Step169ReplayTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  alias Fix.Replay169
  import GlaPlus.ReplayRuns
  @moduletag :tlc
  @moduletag timeout: 300_000
  @file_ "test/fixtures/replay169.ex"

  defp script(opts) do
    scenario = Scenario.new(Map.put_new(opts, :files, [@file_]))
    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)
    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario))
    Path.expand(path)
  end

  defp single(fun) do
    script(%{
      name: "short_timer_#{fun}",
      clock: :quiet,
      bounds: %{max_int: 2001, max_timer_fires: 1},
      nodes: [left: [:alice], right: [:bob]],
      clients: [alice: {Replay169, fun, []}, bob: {Replay169, :idle, []}],
      finally: [{Replay169, :missed}]
    })
  end

  test "a multi_call cancels its timer when there are no peers to wait for" do
    assert reproduced(single(:empty)) =~ "alice: {:ok, true}"
  end

  test "a timer beyond the replay limit gets no script" do
    assert_raise ArgumentError, ~r/at most 2000 ms/, fn -> single(:long) end
  end

  test "the OTP multi_call timer expires before an answer" do
    path =
      script(%{
        name: "multi169",
        clock: :quiet,
        bounds: %{max_int: 1000, max_timer_fires: 1},
        nodes: [left: [:alice], right: [:bob]],
        registered: [:bob],
        keep_alive: [:bob],
        clients: [alice: {Replay169, :multi, [{:pid, :bob}]}, bob: {Replay169, :idle, []}],
        finally: [{Replay169, :missed}]
      })

    assert reproduced(path) =~ "alice: {:ok, true}"
  end

  for mode <- [:wait, :cancel] do
    @tag :full
    test "real timer: #{mode}" do
      path =
        script(%{
          name: "timer169_#{unquote(mode)}",
          clock: :quiet,
          bounds: %{max_int: 1000, max_timer_fires: 1},
          nodes: [left: [:alice], right: [:bob]],
          clients: [alice: {Replay169, :timer, [unquote(mode)]}, bob: {Replay169, :idle, []}],
          finally: [{Replay169, :missed}]
        })

      assert reproduced(path) =~ "alice: {:ok, true}"
      dir = changed_program(path, @file_, ":hello", ":different")
      could_not(path, ~r/alice, start_timer/, dir)
    end
  end

  for mod <- [Replay169.Door, Replay169.States] do
    @tag :full
    test "remote cast and call with #{inspect(mod)}" do
      path =
        script(%{
          name: "sm169_#{List.last(Module.split(unquote(mod)))}",
          nodes: [left: [:alice], right: [:door]],
          clients: [alice: {Replay169, :call, [{:pid, :door}]}],
          statems: [door: {unquote(mod), nil}],
          finally: [{Replay169, :wrong}]
        })

      assert reproduced(path) =~ "door: {:alive, {:state, {:open, 2}}}"
      dir = changed_program(path, @file_, "cast(door, :open)", "cast(door, :shut)")
      could_not(path, ~r/alice, cast/, dir)
    end
  end
end
