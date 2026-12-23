defmodule GlaPlus.Step4ReviewRegressionsTest do
  @moduledoc """
  Regressions for defects found in review: cases where the checker said
  PASS for behaviour that differs from the BEAM, reported a crash for a
  valid program, or could act on the wrong files.
  """
  use ExUnit.Case, async: false
  import GlaPlus.ModelCase
  alias GlaPlus.{Check, Loader}

  @moduletag :tlc
  @moduletag timeout: 600_000
  @compile {:no_warn_undefined, [Fix.Review]}

  @file_ "test/fixtures/review.ex"

  defp results(name, clients, extra \\ %{}) do
    Check.run(
      Map.merge(
        %{
          name: name,
          files: [@file_],
          clients: clients,
          bounds: %{max_mailbox: 2, min_int: 0, max_int: 2},
          props: "scenarios/results_props.tla",
          allow_crash: true,
          observe: true
        },
        extra
      )
    )
  end

  describe "a guard that leaves the integer range" do
    @tag :full
    test "is inconclusive, never a silent fall-through to the next clause" do
      r = results("guard_overflow", c1: {Fix.Review, :guard_overflow, [2]})
      assert r.kind == :inconclusive
      assert r.reason =~ "integer bound exceeded inside a guard"
    end

    @tag :full
    test "inside the range it agrees with the BEAM" do
      Loader.compile_file(@file_)
      assert Fix.Review.guard_overflow(1) == :bigger
      r = results("guard_in_range", c1: {Fix.Review, :guard_overflow, [1]})
      assert terminals(r) == ["(c1 :> <<\"ok\", :bigger>>)"]
    end

    @tag :full
    test "a real guard error still just fails the guard" do
      Loader.compile_file(@file_)
      assert Fix.Review.guard_overflow(:a) == :fallback
      r = results("guard_error", c1: {Fix.Review, :guard_overflow, [:a]})
      assert terminals(r) == ["(c1 :> <<\"ok\", :fallback>>)"]
    end
  end

  describe "send/2 destinations" do
    @tag :full
    test "an unregistered name raises badarg, as on the BEAM" do
      Loader.compile_file(@file_)
      assert_raise ArgumentError, fn -> Fix.Review.send_to(:gla_no_such_process) end

      r = results("send_missing_name", c1: {Fix.Review, :send_to, [:nosuchname]})
      assert terminals(r) == ["(c1 :> <<\"exit\", {:badarg, []}>>)"]
    end

    @tag :full
    test "a registered name receives the message" do
      r =
        results("send_registered", [c1: {Fix.Review, :send_to, [:srv]}], %{
          servers: [srv: {Fix.ReviewServer, :idle}],
          registered: [:srv],
          props: nil,
          observe: false,
          allow_crash: false
        })

      assert r.kind == :pass
    end

    test "a live pid receives the message; send returns the message" do
      r =
        results("send_pid", [c1: {Fix.Review, :send_to, [{:pid, :srv}]}], %{
          servers: [srv: {Fix.ReviewServer, :idle}]
        })

      assert terminals(r) == ["(c1 :> <<\"ok\", :hello>>)"]
    end

    @tag :full
    test "a pid that is dead or dying is fine: the message is dropped" do
      r =
        results("send_dead_pid", [c1: {Fix.Review, :send_to, [{:pid, :srv}]}], %{
          servers: [srv: {Fix.ReviewServer, :stop_now}]
        })

      assert terminals(r) == ["(c1 :> <<\"ok\", :hello>>)"]
    end

    @tag :full
    test "something that is neither a pid nor a name raises badarg" do
      Loader.compile_file(@file_)
      assert_raise ArgumentError, fn -> Fix.Review.send_to(42) end
      r = results("send_garbage", c1: {Fix.Review, :send_to, [1]})
      assert terminals(r) == ["(c1 :> <<\"exit\", {:badarg, []}>>)"]
    end
  end

  describe "callback return values" do
    defp call(name, request, extra \\ %{}) do
      Check.run(
        Map.merge(
          %{
            name: name,
            files: [@file_],
            servers: [srv: {Fix.ReviewServer, :idle}],
            clients: [c1: {Fix.ReviewClient, :call, [{:pid, :srv}, request]}],
            bounds: %{max_mailbox: 2, min_int: 0, max_int: 2}
          },
          extra
        )
      )
    end

    # modelled since step 17; this server has no handle_continue/2
    test "{:continue, _} without a handle_continue/2 fails as on the BEAM" do
      r = call("return_continue", :continue)
      assert r.kind == :counterexample and r.property == "NoCrash"
      assert Check.format(r) =~ "undef"
    end

    @tag :full
    test "a form OTP rejects is a crash" do
      r = call("return_nonsense", :nonsense)
      assert r.kind == :counterexample and r.property == "NoCrash"
      assert Check.format(r) =~ "EXITS with {:bad_return_value, :nonsense}"
    end

    @tag :full
    test "{:stop, reason, reply, state}: the caller gets the reply, the state is kept, a normal stop is not a failure" do
      r = call("return_stop_reply", :bye, %{props: "scenarios/results_props.tla", observe: true})
      assert r.kind == :pass
      assert terminals(r) == ["(c1 :> <<\"ok\", :bye>>)"]

      # the last state of a run that finishes: the probe's counterexample
      # (a pass no longer runs the probe by itself)
      {:finished, raw} = GlaPlus.TLC.run(r.dir, config: "probe.cfg")
      state = GlaPlus.TLC.Output.parse(raw)
      final = List.last(state.trace).vars["st"]
      assert GlaPlus.TLC.Value.term(GlaPlus.TLC.Value.get(final, {:mv, "srv"})) == ":final"
    end
  end

  @tag :full
  test "deferred replies switch the wait-for-cycle check off and say so" do
    r = Check.run(GlaPlus.Scenario.load("scenarios/ping_pong_fixed.exs"))
    assert r.kind == :pass
    assert Enum.any?(r.assumptions, &(&1 =~ "wait-for-cycle check is off"))
    refute File.read!(Path.join(r.dir, "MC.cfg")) =~ "NoWaitCycle"

    r = Check.run(GlaPlus.Scenario.load("scenarios/ping_pong.exs"))
    assert File.read!(Path.join(r.dir, "MC.cfg")) =~ "NoWaitCycle"
  end

  test "an edited source file is recompiled, and the manifest names the code that was checked" do
    path = Path.join([GlaPlus.TLC.work_dir(), "mutants", "Stale.ex"])
    File.mkdir_p!(Path.dirname(path))
    source = "test/fixtures/counter_fixed.ex" |> File.read!() |> String.replace("Fix.", "Stale.")

    scenario = counter("stale", path, Stale.CounterFixed, Stale.CounterFixedClient, 2)

    File.write!(path, source)
    first = Check.run(scenario)
    assert first.kind == :pass

    File.write!(path, String.replace(source, "{:reply, :ok, n + 1}", "{:reply, :error, n + 1}"))
    second = Check.run(scenario)
    assert second.kind == :counterexample

    digest = fn r ->
      (r.dir
       |> Path.join("manifest.json")
       |> File.read!()
       |> :json.decode())["modules"]["Stale.CounterFixed"]
    end

    assert digest.(second) == Loader.beam_digest(Stale.CounterFixed)
  end

  test "scenario names cannot point outside the run directory" do
    for name <- ["../escape", "a/b", "", "..", "x y"] do
      assert_raise ArgumentError, fn -> GlaPlus.Scenario.new(%{name: name}) end
      assert_raise ArgumentError, fn -> GlaPlus.RunDir.prepare(name, []) end
    end
  end
end
