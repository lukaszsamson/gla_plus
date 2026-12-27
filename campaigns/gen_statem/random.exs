# mix run --no-compile campaigns/gen_statem/random.exs SEED CHECKS [PER_CHECK]
#
# Random plans for the machines of client.ex, PER_CHECK of them (default 8)
# one after the other in one check. Every event and every enter call of the
# states :a, :b, :c may get a reaction: a change of state or none, postpone,
# next_event, timeouts of any kind and time, update, cancel, a callback that
# is busy. Prints the programs for which the model and the BEAM (12 runs)
# differ, and a count. A plan that has reacted 14 times does nothing more.
[seed, checks | rest] = Enum.map(System.argv(), &String.to_integer/1)
per_check = List.first(rest) || 8
here = __DIR__
Code.compile_file(Path.join(here, "compare.ex"))
:rand.seed(:exsss, {seed, seed, seed})

defmodule GS.Random do
  @states [:a, :b, :c]
  @contents [:x, :y, :z, :i, :s]

  def program do
    enter? = :rand.uniform(2) == 1
    module = Enum.random(if enter?, do: [GS.HE, GS.SE], else: [GS.H, GS.S])

    events =
      for s <- @states, c <- @contents, :rand.uniform(10) <= 6, do: {{s, c}, reaction(false)}

    enters =
      for s <- @states, enter?, :rand.uniform(10) <= 6, do: {{:enter, s}, {:keep, actions(true)}}

    plan =
      Map.new(events ++ enters ++ [limit: 14, tell_enter: true, init: actions(false)])

    steps =
      for _ <- 1..(2 + :rand.uniform(3)) do
        if :rand.uniform(5) == 1,
          do: {:nap, Enum.random([37, 83, 141])},
          else: {:cast, Enum.random([:x, :y, :z])}
      end

    {0, [module], plan, steps, []}
  end

  defp reaction(nested?) do
    case :rand.uniform(10) do
      n when n <= 4 -> {:next, Enum.random(@states), actions(false)}
      n when n <= 7 -> {:keep, actions(false)}
      8 -> {:repeat, actions(false)}
      9 when not nested? -> {:nap, Enum.random([53, 97]), reaction(true)}
      9 -> {:keep, []}
      10 -> {:keep, [:postpone]}
    end
  end

  defp actions(enter?), do: for(_ <- 1..(:rand.uniform(4) - 1)//1, do: action(enter?))

  defp action(enter?) do
    kind = Enum.random([:state_timeout, :timeout, {:timeout, :k}, {:timeout, :l}])

    case :rand.uniform(if enter?, do: 7, else: 10) do
      n when n <= 3 -> {kind, Enum.random([29, 61, 103, 167, 211]), content()}
      n when n <= 5 -> {kind, 0, content()}
      6 -> {kind, :cancel}
      7 -> if(:rand.uniform(2) == 1, do: {kind, :update, content()}, else: {:postpone, false})
      n when n <= 9 -> {:next_event, :internal, content()}
      10 -> :postpone
    end
  end

  defp content, do: Enum.random(@contents)
end

batches =
  for _ <- 1..checks do
    programs = for _ <- 1..per_check, do: GS.Random.program()

    # (the atom update changes how the kernel does it: not in all batches)
    if :rand.uniform(2) == 1,
      do: programs,
      else:
        Enum.map(programs, fn p ->
          put_elem(
            p,
            2,
            p |> elem(2) |> Map.new(fn {k, v} -> {k, GS.Compare.without_update(v)} end)
          )
        end)
  end

results =
  for {programs, i} <- Enum.with_index(batches, 1) do
    {result, model} = GS.Compare.model_of_many("gs_random_#{seed}_#{i}", programs, here)

    if model == nil,
      do:
        IO.puts(
          "batch #{i}: #{result.kind} #{String.slice("#{result.reason || result.property}", 0, 300)}"
        )

    {programs, model}
  end

GS.Compare.jitter()

counts =
  for {programs, model} <- results, model != nil, {program, i} <- Enum.with_index(programs) do
    beam = GS.Compare.beam(program, hd(elem(program, 1)), 12)
    of_model = MapSet.new(model, &Enum.at(&1, i))
    lacks = Map.reject(beam, fn {v, _} -> v in of_model end)

    if lacks == %{} do
      if MapSet.size(of_model) > map_size(beam), do: :model_has_more, else: :same
    else
      {_, [module], plan, steps, _} = program

      IO.puts(
        "---- #{inspect(module)}\nplan: #{inspect(plan, limit: :infinity)}\nsteps: #{inspect(steps)}"
      )

      IO.puts(
        "model: #{inspect(Enum.to_list(of_model), limit: :infinity)}\nBEAM: #{inspect(beam, limit: :infinity)}"
      )

      :differs
    end
  end

IO.puts("seed #{seed}: #{inspect(Enum.frequencies(counts))}")
