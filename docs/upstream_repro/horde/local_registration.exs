# elixir local_registration.exs
# Each trial has a fresh key. No peers, conflicts, sleeps or forced scheduling.
Mix.install([{:horde, "0.10.0"}, {:delta_crdt, "0.6.4"}])

defmodule Repro do
  def lookup(key) do
    {:ok, _} = Horde.Registry.register(:pool, key, :first)
    owner = self()

    result =
      case Horde.Registry.lookup(:pool, key) do
        [] -> :missing
        [{^owner, :first}] -> :visible
      end

    # The registry processes the queued CRDT diff before answering this call.
    _ = GenServer.call(:pool, :members)
    [{^owner, :first}] = Horde.Registry.lookup(:pool, key)
    :ok = Horde.Registry.unregister(:pool, key)
    result
  end

  def via(key) do
    name = {:via, Horde.Registry, {:pool, key}}
    {:ok, pid} = Agent.start_link(fn -> :up end, name: name)

    result =
      try do
        Agent.get(name, & &1)
      catch
        :exit, {:noproc, _} -> :noproc
      end

    :up = Agent.get(pid, & &1)
    _ = GenServer.call(:pool, :members)
    ^pid = GenServer.whereis(name)
    :up = Agent.get(name, & &1)
    :ok = Agent.stop(pid)
    result
  end
end

{:ok, _} = Horde.Registry.start_link(keys: :unique, name: :pool)
runs = String.to_integer(System.get_env("RUNS", "5000"))

for operation <- [:lookup, :via] do
  1..runs
  |> Enum.frequencies_by(fn i -> apply(Repro, operation, [{operation, i}]) end)
  |> IO.inspect(label: Atom.to_string(operation))
end
