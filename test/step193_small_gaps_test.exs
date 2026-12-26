defmodule GlaPlus.Step193SmallGapsTest do
  @moduledoc """
  Step 193. `:maps.from_keys/2`; a function that takes arguments handed to
  `spawn_opt/2`, which takes it on every release, where `spawn_monitor/1`
  (and `spawn_link/1` of OTP 29) raises `badarg`; the message for a list of
  spawn options that is a value. The programs are run on the BEAM too.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @file_ "test/fixtures/small_gaps.ex"
  @fix Fix.SmallGaps
  @otp List.to_integer(:erlang.system_info(:otp_release))
  @runs 300

  setup_all do
    Loader.compile_file(@file_)
    :ok
  end

  # (a process that is started ends with badarity: that is no error here)
  defp check(fun, args) do
    Check.run(%{
      name: "small_gaps_#{fun}",
      files: [@file_],
      clients: [alice: {@fix, fun, args}],
      checks: [:one_outcome],
      skip_generic: ["NoCrash"],
      bounds: %{max_spawns: 9}
    })
  end

  # The results of all runs of the model, each once.
  defp model(fun, args) do
    r = check(fun, args)
    assert is_list(r.terminals), Check.format(r)
    r.terminals |> Enum.map(& &1.alice) |> Enum.uniq()
  end

  # The results on the BEAM, each in a process of its own.
  defp beam(fun, args) do
    for _ <- 1..@runs, uniq: true do
      {pid, ref} = spawn_monitor(fn -> exit({:value, apply(@fix, fun, args)}) end)

      receive do
        {:DOWN, ^ref, :process, ^pid, {:value, value}} -> {:ok, value}
        {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
      after
        5_000 -> flunk("#{fun} did not end on the BEAM")
      end
    end
  end

  test "maps:from_keys/2: the BEAM's maps and its badarg" do
    # (a scenario's arguments cannot have an improper list)
    assert [{:ok, [map | _] = maps}] = beam(:keys, [:tail])
    assert map == %{:a => [], {:x, 1} => [], "b" => [], 1 => []}
    assert Enum.take(maps, -3) == [:badarg, :badarg, :badarg]
    assert model(:keys, [:tail]) == [{:ok, maps}]
  end

  # {what the caller gets, the monitor's message, the link's}
  @plain {:pid, :no_monitor, :no_link}
  @link {:pid, :no_monitor, :badarity}
  @monitor {:pid_and_ref, {:DOWN, :badarity}, :no_link}
  @tag_ {:pid_and_ref, {:t, :badarity}, :no_link}
  @both {:pid_and_ref, {:DOWN, :badarity}, :badarity}
  @both_tag {:pid_and_ref, {:t, :badarity}, :badarity}

  test "spawn/1, spawn_link/1 and spawn_monitor/1 of a function that takes an argument" do
    link = if @otp >= 29, do: :badarg, else: @link
    expected = [ok: [spawn: @plain, spawn_link: link, spawn_monitor: :badarg]]
    assert beam(:plain, []) == expected
    assert model(:plain, []) == expected
  end

  test "spawn_opt/2 takes a function of any arity, on every release" do
    expected = [
      ok: [@plain, @link, @monitor, @monitor, @tag_, @both, @both_tag, @link, @monitor]
    ]

    assert beam(:written, []) == expected
    assert model(:written, []) == expected
  end

  for {opts, expected} <- [
        {[:link], @link},
        {[:monitor], @monitor},
        {[:link, :monitor], @both},
        {[:monitor, :link], @both}
      ] do
    @tag :full
    test "spawn_opt/2 with the value #{inspect(opts)}" do
      opts = unquote(opts)
      expected = [ok: unquote(Macro.escape(expected))]
      assert beam(:value, [opts]) == expected
      assert model(:value, [opts]) == expected
      assert beam(:no_function, [opts]) == [ok: :badarg]
      assert model(:no_function, [opts]) == [ok: :badarg]
    end
  end

  test "a list of options that is a value: the message says what to write out" do
    text = :options |> check([[monitor: [tag: :mine]]]) |> Check.format()
    assert text =~ "UNSUPPORTED  spawn_opt with options other than link and monitor"
    assert text =~ "have to be written out in the call"
    # (on the BEAM the program is right)
    assert beam(:options, [[monitor: [tag: :mine]]]) == [ok: :ok]
  end
end
