# One scenario in the model and on the BEAM: the two sets of outcomes.
defmodule GS.Compare do
  @moduledoc false
  @compile {:no_warn_undefined, GS.C}

  # every outcome of the model
  def model(name, {_, _, plan, steps, opts}, module, signals, here) do
    scenario = %{
      name: name,
      files: [Path.join(here, "jitter.ex"), Path.join(here, "client.ex")],
      clients: [c1: {GS.C, :run, args(module, plan, steps, opts)}],
      clock: Keyword.get(opts, :clock, :quiet),
      async_signals: signals == "async",
      observe: {GS.P, :ends},
      allow_crash: true,
      skip_generic: ["NoCrash"],
      timeout: String.to_integer(System.get_env("GS_TLC_TIMEOUT") || "110"),
      bounds: %{
        max_mailbox: 12,
        min_int: -10,
        max_int: 20_000,
        max_spawns: 4,
        max_timer_fires: 12,
        max_call_timeouts: 3
      }
    }

    GlaPlus.Check.run(scenario)
  end

  # The outcomes of several programs, done one after the other in one check:
  # lists with an outcome for each.
  def model_of_many(name, programs, here) do
    many = for {_, [module], plan, steps, opts} <- programs, do: args(module, plan, steps, opts)

    result =
      GlaPlus.Check.run(%{
        name: name,
        files: [Path.join(here, "jitter.ex"), Path.join(here, "client.ex")],
        clients: [c1: {GS.C, :many, [many]}],
        clock: :quiet,
        observe: {GS.P, :ends},
        allow_crash: true,
        skip_generic: ["NoCrash"],
        timeout: 110,
        bounds: %{
          max_mailbox: 60,
          min_int: -10,
          max_int: 100_000,
          max_spawns: length(programs),
          max_timer_fires: 200,
          max_stack: 100
        }
      })

    {result,
     (is_list(result.terminals) && Enum.map(result.terminals, fn {:ok, list} -> list end)) || nil}
  end

  def without_update(reaction) do
    case reaction do
      {_, :update, _} -> {:postpone, false}
      list when is_list(list) -> Enum.map(list, &without_update/1)
      {a, b, c} -> {a, b, without_update(c)}
      {a, b} -> {a, without_update(b)}
      other -> other
    end
  end

  # what `runs` runs on the BEAM gave, with how often: %{outcome => count}
  def beam({_, _, plan, steps, opts}, module, runs, at_once \\ 40) do
    Logger.configure(level: :none)
    args = args(module, plan, steps, opts)

    1..runs
    |> Task.async_stream(fn _ -> one(args) end,
      max_concurrency: at_once,
      timeout: :infinity,
      ordered: false
    )
    |> Enum.frequencies_by(fn {:ok, outcome} -> outcome end)
  end

  defp one(args) do
    {pid, ref} = spawn_monitor(fn -> exit({:outcome, apply(GS.C, :run, args)}) end)

    receive do
      {:DOWN, ^ref, _, _, {:outcome, outcome}} -> outcome
      {:DOWN, ^ref, _, _, reason} -> {:driver_died, GS.C.norm(reason)}
    after
      10_000 ->
        Process.exit(pid, :kill)
        :does_not_end
    end
  end

  # A gap's program, `module.function()`, in the model and on the BEAM: prints
  # what each gives.
  def gap(name, file, module, function, opts \\ []) do
    result =
      GlaPlus.Check.run(%{
        name: "gs_gap_#{name}",
        files: [file],
        clients: [c1: {module, function, []}],
        clock: Keyword.get(opts, :clock, :quiet),
        observe: {module, :ends},
        allow_crash: true,
        skip_generic: ["NoCrash"],
        timeout: 60,
        bounds: %{
          max_mailbox: 8,
          max_int: 20_000,
          max_spawns: 4,
          max_timer_fires: 8,
          max_call_timeouts: 2
        }
      })

    Logger.configure(level: :none)

    model =
      if is_list(result.terminals),
        do: result.terminals |> Enum.map(&elem(&1, 1)) |> Enum.sort() |> inspect(),
        else: "#{result.kind}: #{result.reason || result.property}"

    runs = opts[:runs] || 100

    beam =
      1..runs
      |> Task.async_stream(fn _ -> own(module, function) end,
        max_concurrency: 40,
        timeout: :infinity
      )
      |> Enum.frequencies_by(fn {:ok, v} -> v end)

    IO.puts("#{name}\n  model: #{String.slice(model, 0, 400)}\n  BEAM:  #{inspect(beam)}")
  end

  # (in a process of its own: what is left in the mailbox stays with it)
  defp own(module, function) do
    {pid, ref} = spawn_monitor(fn -> exit({:outcome, apply(module, function, [])}) end)

    receive do
      {:DOWN, ^ref, _, ^pid, {:outcome, outcome}} -> outcome
      {:DOWN, ^ref, _, ^pid, _} -> :died
    end
  end

  # On the BEAM the drivers wait for a random moment before each step.
  def jitter do
    Code.compiler_options(ignore_module_conflict: true)

    Code.compile_string("""
    defmodule GS.Jitter do
      def pause do
        case :rand.uniform(4) do
          1 -> :erlang.yield()
          2 -> spin(:rand.uniform(300))
          3 -> spin(:rand.uniform(3000))
          4 -> :ok
        end
      end

      defp spin(0), do: :ok
      defp spin(n), do: spin(n - 1)
    end
    """)
  end

  defp args(module, plan, steps, opts),
    do: [module, plan, steps, opts[:idle] || 400, Keyword.get(opts, :link, true)]
end
