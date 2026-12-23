defmodule GlaPlus.Step68AgentTest do
  @moduledoc """
  `Agent`, from Elixir's own source (`Agent` and `Agent.Server`, a
  GenServer whose requests carry functions). Compared with the BEAM;
  where the program has a race, the BEAM's outcome has to be one of the
  model's.

  Not there: the forms with a module, a function name and arguments
  when the module is a library's (`Agent.update(agent, Map, :put,
  [k, v])`): `apply/3` finds only functions of the scenario's modules.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  @tag :full
  test "get, update, get_and_update, cast, stop: the BEAM's one outcome" do
    statements = [
      """
      isolated(fn ->
        {:ok, a} = Agent.start_link(fn -> 0 end)
        t = Task.async(fn -> Agent.update(a, &(&1 + 1)) end)
        old = Agent.get_and_update(a, &{&1 < 2, &1 + 1})
        Task.await(t)
        v = Agent.get(a, & &1)
        :ok = Agent.stop(a)
        {old, v, Process.alive?(a)}
      end)
      """,
      """
      isolated(fn ->
        {:ok, a} = Agent.start_link(fn -> %{} end, name: :fz_agent)
        :ok = Agent.cast(:fz_agent, &Map.put(&1, :k, 1))
        :ok = Agent.update(:fz_agent, &Map.put(&1, :j, 2))
        {Agent.get(a, &Enum.sort(Map.keys(&1))), Agent.get(:fz_agent, &Map.get(&1, :k))}
      end)
      """,
      # a function that raises takes the agent down, and the caller with it
      """
      isolated(fn ->
        Process.flag(:trap_exit, true)
        {:ok, a} = Agent.start_link(fn -> 0 end)
        r = try do Agent.get(a, fn _ -> raise "no" end) catch :exit, _ -> :exited end
        {r, receive do {:EXIT, ^a, _} -> :down end}
      end)
      """
    ]

    results = Fuzz.Proc.compare(statements)
    bad = for {s, r} <- Enum.zip(statements, results), r != :same, do: {s, r}
    assert bad == []
  end

  test "read, then write: the lost update of two callers, as one of the outcomes" do
    racy = """
    isolated(fn ->
      {:ok, a} = Agent.start_link(fn -> 0 end)
      t = Task.async(fn -> n = Agent.get(a, & &1); Agent.update(a, fn _ -> n + 1 end) end)
      n = Agent.get(a, & &1)
      Agent.update(a, fn _ -> n + 1 end)
      Task.await(t)
      Agent.get(a, & &1)
    end)
    """

    assert Fuzz.Proc.compare([racy], race: true) == [:same]
  end
end
