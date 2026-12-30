Code.require_file("fixtures/step217_big.ex", __DIR__)

defmodule GlaPlus.Step217BigLiteralsTest do
  # TLC has integers of 32 bits. A comparison with a larger literal has an
  # answer that needs the other side only (step 217): the guards of OTP that
  # compare a timeout with 4294967295 stopped the check.
  use ExUnit.Case, async: false
  alias GlaPlus.Check
  alias Fix.Step217.{Big, Requests}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @fixture "test/fixtures/step217_big.ex"

  defp model(name, mod, fun, args, opts \\ []) do
    Check.run(
      Map.merge(
        %{
          name: "step217_big_#{name}",
          files: [@fixture],
          clients: [alice: {mod, fun, args}],
          checks: [:one_outcome],
          bounds: %{max_int: 10_000, max_spawns: 1}
        },
        Map.new(opts)
      )
    )
  end

  defp same(name, fun, args, opts \\ []) do
    r = model(name, Big, fun, args, opts)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [%{alice: {:ok, apply(Big, fun, args)}}]
  end

  @terms [0, 1, -1, 10_000, -10_000, :infinity, nil, "", "a", [], [1, 2], {}, {:abs, 7}] ++
           [{:abs, :x}, %{}, %{at: 1}]

  test "every comparison, as a value, in a guard and in a pattern" do
    same("terms", :all, [@terms])
    same("least", :leasts, [[0, 1, -1, 10_000]])
  end

  @tag :full
  test "of floats" do
    same("floats", :all, [[0.5, -0.5, 1.0]], floats: :fractions)
  end

  test "what needs the value itself still stops the check" do
    for {name, fun, arg} <- [
          {"adds", :adds, 1},
          {"greatest", :greatest, 1},
          {"itself", :itself, true},
          {"held", :held, 1}
        ] do
      r = model(name, Big, fun, [arg])
      assert r.kind == :inconclusive, Check.format(r)
      assert inspect(r.reason) =~ "4294967295 exceeds TLC's range"
    end
  end

  @otp [modules: [:gen_server, :gen], clock: :quiet]
  defp request(name, what, timeout) do
    r = model(name, Requests, :run, [what, timeout], @otp)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    expected = Task.await(Task.async(Requests, :run, [what, timeout]))
    assert r.terminals == [%{alice: {:ok, expected}}]
    expected
  end

  test "a collection of requests with OTP's own code: a finite and an absolute time" do
    assert request("finite", :hold, 20) == :timeout
    assert request("absolute", :hold, {:in, 20}) == :timeout
  end

  @tag :full
  test "a collection of requests: an answer, a time that has gone, no time" do
    assert request("answer", :get, 1_000) == {{:reply, :got}, 0}
    assert request("answer_absolute", :get, {:in, 1_000}) == {{:reply, :got}, 0}
    assert request("gone", :hold, {:in, -5}) == :timeout
    assert request("negative", :hold, -1) == {:error, :badarg}
    assert request("no_time", :hold, :soon) == {:error, :badarg}
  end
end
