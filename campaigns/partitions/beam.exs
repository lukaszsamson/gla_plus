Code.require_file("routing.ex", __DIR__)
Code.require_file("resize.ex", __DIR__)
Code.require_file("replace.ex", __DIR__)

# Also run each endpoint with one operation held until the other finishes.
# Only this BEAM script supplies a gate. The model explores all orders.
for {mode, hold, release, expected} <- [
      {:grow, 2, :looked_up, :before},
      {:grow, :lookup, :grown, :after},
      {:drain, 2, :looked_up, :empty},
      {:drain, :lookup, :grown, :restored},
      {:compete, 2, :shrunk, {1, 2}},
      {:compete, 1, :grown, {2, 1}}
    ] do
  gate =
    spawn_link(fn ->
      receive do
        {:waiting, pid} ->
          receive do
            :done -> send(pid, :go)
          end
      end
    end)

  step = fn
    ^hold ->
      send(gate, {:waiting, self()})

      receive do
        :go -> :ok
      after
        5000 -> exit(:gate_timeout)
      end

    ^release ->
      send(gate, :done)

    _ ->
      :ok
  end

  ^expected = Campaign.Resize.run(mode, step)
  IO.inspect(expected, label: Atom.to_string(mode))
  Supervisor.stop(:pool)
  Supervisor.stop(PartitionSupervisor.Registry)
end

for mode <- [:grow, :drain, :compete] do
  actual = Campaign.Resize.run(mode)

  case mode do
    :grow -> true = actual in [:before, :after]
    :drain -> true = actual in [:empty, :restored]
    :compete -> true = actual in [{1, 2}, {2, 1}]
  end

  Supervisor.stop(:pool)
  Supervisor.stop(PartitionSupervisor.Registry)
end

:replaced = Campaign.Replace.run()
Supervisor.stop(:pool)

:replaced = Campaign.Replace.via()
Supervisor.stop({:via, Registry, {Campaign.Index, :pool}})
Supervisor.stop(Campaign.Index)
Supervisor.stop(PartitionSupervisor.Registry)
