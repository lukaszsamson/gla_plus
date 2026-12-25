defmodule GlaPlus.Step169ReplayTest do
  use ExUnit.Case, async: false
  alias Fix.Replay169
  import GlaPlus.ReplayRuns
  @moduletag :tlc
  @moduletag timeout: timeout(300_000)
  @file_ "test/fixtures/replay169.ex"

  setup_all :start_searches

  defp script(opts), do: replay_script(__MODULE__, Map.put_new(opts, :files, [@file_]))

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

  @tag :full
  test "a multi_call cancels its timer when there are no peers to wait for" do
    assert reproduced(single(:empty)) =~ "alice: {:ok, true}"
  end

  test "a timer beyond the replay limit gets no script" do
    assert_raise ArgumentError, ~r/at most 2000 ms/, fn -> single(:long) end
  end

  defp multi do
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
  end

  @tag :full
  test "the OTP multi_call timer expires before an answer" do
    path = multi()
    assert reproduced(path) =~ "alice: {:ok, true}"
    could_not(drop(path, "no_fire.exs", ~r/timer:, receives/), ~r/has fired by now/)
  end

  @tag :full
  test "a tampered trace of the multi_call timer" do
    path = multi()

    could_not(drop(path, "no_tick.exs", ~r/time passes/), ~r/its time has not passed/)
    could_not(drop(path, "no_demonitor.exs", ~r/demonitor/), ~r/step \d+: /)
    could_not(drop(path, "no_unalias.exs", ~r/unalias/), ~r/step \d+: /)
    not_reproduced(change(path, "end.exs", "alice: {:ok, true}", "alice: {:ok, false}"))
  end

  for mode <- [:wait, :cancel] do
    if mode != :cancel, do: @tag(:full)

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

  defp statem(mod) do
    script(%{
      name: "sm169_#{List.last(Module.split(mod))}",
      nodes: [left: [:alice], right: [:door]],
      clients: [alice: {Replay169, :call, [{:pid, :door}]}],
      statems: [door: {mod, nil}],
      finally: [{Replay169, :wrong}]
    })
  end

  @tag :full
  test "a tampered internal event" do
    path = statem(Replay169.Door)
    inc = ~r/event :internal/

    controls([
      fn ->
        could_not(drop(path, "no_event.exs", inc), ~r/door, /)
      end,
      fn ->
        could_not(
          change_step(path, "content.exs", inc, "{:internal, :inc}}", "{:internal, :dec}}"),
          ~r/door, event/
        )
      end,
      fn ->
        could_not(
          change_step(
            path,
            "result.exs",
            inc,
            "value: {:keep_state, 2}",
            "value: {:keep_state, 3}"
          ),
          ~r/door, ret/
        )
      end
    ])
  end

  for mod <- [Replay169.Door, Replay169.States] do
    @tag :full
    test "a tampered trace with #{inspect(mod)}" do
      path = statem(unquote(mod))

      controls([
        fn ->
          could_not(
            change_step(path, "type.exs", ~r/event :cast/, "{:cast, :open}}", "{:info, :open}}"),
            ~r/door, event/
          )
        end,
        fn ->
          could_not(
            drop(path, "no_cast.exs", ~r/\[door\] receives a mail/),
            ~r/step \d+: .*The delivery at step \d+ has not run/
          )
        end,
        fn ->
          not_reproduced(change(path, "end.exs", "alice: {:ok, 2}", "alice: {:ok, 3}"))
        end
      ])
    end

    @tag :full
    test "remote cast and call with #{inspect(mod)}" do
      path = statem(unquote(mod))
      assert reproduced(path) =~ "door: {:alive, {:state, {:open, 2}}}"
      dir = changed_program(path, @file_, "cast(door, :open)", "cast(door, :shut)")
      could_not(path, ~r/alice, cast/, dir)
    end
  end
end
