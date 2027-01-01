# A :via call can exit with :noproc immediately after a successful start on one node

> **Dropped, 1 January 2027: not to be filed.** It is fixed on main (adb6a25): 20,000 rounds of `local_registration.exs` against that commit gave `lookup: %{visible: 20000}` and `via: %{up: 20000}` on Elixir 1.20.5 / OTP 28. Only the release 0.10.0 has the window.

On Horde 0.10.0, a process started with a Horde.Registry name can be
alive and responsive by PID while the first call by name fails. This
happens on one node with a single registry, one caller, a fresh key
for every start and no competing registrations.

I expected the name to resolve locally once the start returned. Does
Horde intend to guarantee this? The [eventual consistency guide](https://horde.hexdocs.pm/eventual_consistency.html)
describes conflicts between nodes. It's surprising to encounter this
window even without peers.

## Reproduction

Save this as `local_registration.exs` and run `elixir local_registration.exs`.
The race depends on scheduling. Try `RUNS=20000 elixir local_registration.exs`
if it doesn't occur on the first run.

```elixir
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
```

## Observed

One run with Elixir 1.20.5, OTP 28 and delta_crdt 0.6.4 gave

```text
lookup: %{visible: 4643, missing: 357}
via: %{noproc: 5, up: 4995}
```

All 5,000 calls by PID succeeded. After a round trip through the
registry, the same name resolved to the original PID and the named
call succeeded every time. The `:members` call is an internal probe
to show when the entry becomes visible.

## Possible cause

In `Horde.RegistryImpl.handle_call/3`, registration writes to
DeltaCrdt and replies to the caller. The registry still has to handle
the diff that updates the ETS table used by `lookup/2` and
`whereis_name/1`. The caller can reach ETS before the registry handles
that message. This also explains why the simpler register/lookup
sequence can return an empty list.

Would it make sense to make the local entry visible before acknowledging
registration? If this window is intentional, could the Registry docs
mention that even a successful local start can require a retry by name?
