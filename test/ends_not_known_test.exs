defmodule GlaPlus.EndsNotKnownTest do
  @moduledoc """
  The ends of the runs (`terminals`) when the search that collects them
  does not get to its end: the result says that they are not known and
  why, and has no list that reads as "no run finished".
  """
  use ExUnit.Case, async: true
  alias GlaPlus.{Check, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 600_000

  @source """
  defmodule EndsNotKnown do
    # the message can be there or not
    def looks(n) do
      receive do
        :go -> fill(n)
      after
        0 -> receive do: (:never -> :ok)
      end
    end

    def tells(pid), do: send(pid, :go)

    def done(view), do: view.result.c1

    defp fill(0), do: :filled
    defp fill(n), do: (send(self(), n); fill(n - 1))
  end
  """

  defp run(name, n, opts \\ []) do
    file =
      Path.join(System.tmp_dir!(), "gla_ends_#{name}_#{System.unique_integer([:positive])}.ex")

    File.write!(file, @source)
    on_exit(fn -> File.rm(file) end)

    Check.run(
      Map.merge(
        %{
          name: "ends_not_known_" <> name,
          files: [file],
          clients: [c1: {EndsNotKnown, :looks, [n]}, c2: {EndsNotKnown, :tells, [{:pid, :c1}]}],
          checks: [:one_outcome],
          bounds: %{max_mailbox: 4}
        },
        Map.new(opts)
      )
    )
  end

  test "a deadlock with all its ends" do
    r = run("known", 2)
    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
    assert [%{c1: {:ok, :filled}, c2: {:ok, :go}}] = r.terminals
    assert r.terminals_reason == nil
    refute Check.format(r) =~ "NOT KNOWN"
  end

  # The deadlock is a few steps from the start, the full mailbox is
  # behind it: the check stops at the first, the search for the ends at
  # the second.
  test "a deadlock whose other runs exceed a bound" do
    r = run("bound", 6)
    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
    assert r.terminals == nil
    assert r.terminals_reason =~ ~r/the search that collects them stopped: .*mailbox/
    assert Check.format(r) =~ "terminal observations: NOT KNOWN (the search that collects them"
  end

  @tag :full
  test "a random search does not collect them, and a scenario without ends says nothing" do
    r =
      run("random", 2,
        checks: [],
        observe: {EndsNotKnown, :done},
        search: {:random, runs: 50, depth: 50, seed: 1}
      )

    assert r.terminals == nil and r.terminals_reason == "a random search does not collect them"

    r = run("not_asked", 2, checks: [])
    assert r.terminals == nil and r.terminals_reason == nil
  end

  test "the time limit of the search for the ends" do
    r = %Check{
      kind: :counterexample,
      property: "Deadlock",
      terminals_reason: "the search that collects them did not finish within 300 s"
    }

    assert Check.format(r) =~
             "terminal observations: NOT KNOWN (the search that collects them did not finish within 300 s)"

    # (what the tests compare raises on it, and does not see an empty list)
    assert_raise Protocol.UndefinedError, fn -> Enum.map(r.terminals, &TwoNodes.norm/1) end
  end
end
