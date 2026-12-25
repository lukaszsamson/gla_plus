# Routing during a shrink

Run from the root of GLA+ on Elixir 1.20.5 and OTP 28.

```sh
mix gla.check campaigns/partitions/routing.exs --exhaustive
elixir -r campaigns/partitions/routing.ex -e '{true, true, true} = Campaign.Routing.run()'
```

One process shrinks a named `PartitionSupervisor` from two partitions to
one. Another looks up key 1 during the race and again after the resize
returns. During the race either original pid is acceptable. Afterwards
the returned pid must be the live child for partition 0.

The model runs the installed supervisor with two schedulers reported.
Registry setup is stubbed and the registry lock runs its callback directly.
Only one process calls `resize!/2`, so this does not exercise contention
between resizers or prove a pid stays alive after a racing lookup.
