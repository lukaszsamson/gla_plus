defmodule GlaPlus.Scenario do
  @moduledoc """
  A finite scenario: which processes exist, what the clients do, the bounds
  and the property. Plain data; see `scenarios/*.exs`.

      %{
        name: "two_increments",
        files: ["test/fixtures/counter.ex"],
        servers: [srv: {Fix.Counter, 0}],
        clients: [a: {Fix.CounterClient, :increment, [{:pid, :srv}]}],
        bounds: %{max_mailbox: 2, min_int: 0, max_int: 2},
        props: "scenarios/counter_props.tla",
        invariants: ["NoLostIncrement"],
        observe: true
      }

  `ebin` lists directories of already compiled code to load `modules` from
  (for checking a dependency without copying its source).

  `stubs` replaces functions the model cannot or should not run (the
  network, the clock, random numbers) by functions written in Elixir for
  the model: `%{{System, :system_time, 1} => {MyStubs, :system_time}}`. The
  stub has the same arity, is compiled like any other code of the scenario,
  and may use `GlaPlus.Model.choose/1`. Private functions can be replaced
  too. Every replacement is listed among the result's assumptions.

  A client exits with reason `:normal` when its function returns, as a
  process does: its links and monitors are told and its ETS tables are
  deleted. List a client in `keep_alive` if it stands for a process that
  goes on living (a test process, a supervisor). `expect_exit: [name:
  reason]` declares that a process is meant to end with that exit reason:
  it is then not a crash, and a run in which it happens counts as finished.

  `shared_ets: true` lets processes use each other's ETS tables as the
  BEAM would (protection, `give_away`, heirs). Every use of a table is
  then a step of its own, which costs states; without it a table used by
  a process that does not own it stops the check.

  `{:pid, name}` in arguments stands for that process's pid. Names listed in
  `registered` can also be reached as atoms. `properties` are temporal
  formulas (for refinement checks). `allow_crash: true` drops the generic
  NoCrash invariant, for scenarios where an exit is an expected outcome;
  `skip_generic` drops other generic invariants by name. `observe: true` requires the
  property module to define `TerminalObs`.
  """

  defstruct name: nil,
            files: [],
            modules: [],
            ebin: [],
            # %{{Mod, :fun, arity} => {StubMod, :fun}}
            stubs: %{},
            servers: [],
            # gen_statem processes: [name: {Module, init_arg}]
            statems: [],
            clients: [],
            # clients that stay alive after their function returns
            keep_alive: [],
            # processes that are meant to end with an exit: [name: reason]
            expect_exit: [],
            # timers with a budget of their own: %{idle: n} for the timeout a
            # callback returns, %{"file.ex:line" => n} for timers started there
            timer_budgets: %{},
            # time is modelled: a clock that jumps to the next timer, timers
            # fire when their time has come, monotonic_time reads the clock.
            # true: time may pass at any moment; :quiet: only when no process
            # can take a step (code takes no time)
            clock: false,
            # ETS tables are used by processes other than their owner
            shared_ets: false,
            # nil: a float stops the check as unsupported. :fractions: floats
            # are exact fractions, which is not what a double is (0.1 + 0.2
            # == 0.3 holds); a result then holds for that arithmetic only
            floats: nil,
            registered: [],
            # what a replay of a counterexample on the BEAM is expected to
            # end with (see GlaPlus.Replay): [client: {:ok, value} | {:exit,
            # reason} | :waiting, server: {:state, value}]
            replay: [],
            bounds: %{},
            props: nil,
            invariants: [],
            properties: [],
            allow_crash: false,
            skip_generic: [],
            observe: false,
            timeout: 300,
            # seconds the translation to TLA+ may take, before TLC starts
            translate_timeout: 300,
            # TLC worker threads; a number or "auto"
            workers: 1

  @typedoc "A process of the scenario, by the name the scenario gives it."
  @type name :: atom()

  @typedoc """
  An argument of a scenario's process: any term the model has, with
  `{:pid, name}` for the pid of another process of the scenario.
  """
  @type arg :: term()

  @type t :: %__MODULE__{
          name: String.t() | nil,
          files: [Path.t()],
          modules: [module()],
          ebin: [Path.t()],
          stubs: %{optional({module(), atom(), arity()}) => {module(), atom()}},
          servers: [{name(), {module(), arg()}}],
          statems: [{name(), {module(), arg()}}],
          clients: [{name(), {module(), atom(), [arg()]}}],
          keep_alive: [name()],
          expect_exit: [{name(), term()}],
          timer_budgets: %{optional(:idle | String.t()) => non_neg_integer()},
          clock: boolean() | :quiet,
          shared_ets: boolean(),
          floats: nil | :fractions,
          registered: [name()],
          replay: keyword(),
          bounds: %{optional(atom()) => integer()},
          props: Path.t() | nil,
          invariants: [String.t()],
          properties: [String.t()],
          allow_crash: boolean(),
          skip_generic: [String.t()],
          observe: boolean(),
          timeout: pos_integer(),
          translate_timeout: pos_integer(),
          workers: pos_integer() | String.t()
        }

  # Process names become TLA+ constants, so none may be an identifier the
  # hand-written TLA+ uses (operators, parameters, bound variables). The
  # list is read from those files, without their comments and strings.
  @tla_files Path.wildcard(Path.join([__DIR__, "..", "..", "priv", "tla", "*"]))
  for file <- @tla_files, do: @external_resource(file)

  @reserved @tla_files
            |> Enum.map(&File.read!/1)
            |> Enum.join("\n")
            |> String.replace(~r/\(\*.*?\*\)/s, " ")
            |> String.replace(~r/\\\*.*/, " ")
            |> String.replace(~r/"(?:[^"\\]|\\.)*"/, " ")
            # record fields (x.field, [field |-> v]) are not identifiers
            |> String.replace(~r/\.[a-z][a-zA-Z0-9]*/, " ")
            |> String.replace(~r/\b[a-z][a-zA-Z0-9]*\s*\|->/, " ")
            |> then(&Regex.scan(~r/\b[a-z][a-zA-Z0-9]*\b/, &1))
            |> List.flatten()
            |> Kernel.++(~w(self to))
            |> Enum.uniq()
  @default_bounds %{
    max_mailbox: 4,
    min_int: -8,
    max_int: 8,
    max_timer_fires: 2,
    max_stack: 16,
    max_spawns: 3,
    max_call_timeouts: 0
  }

  @doc """
  The scenario written in a file: a map, as `new/1` takes it.

  A relative path in `files`, `ebin` or `props` is looked for next to
  the scenario file first, then from the current directory. So a
  scenario works from wherever `mix gla.check` is called (the root of
  an umbrella, the application's own directory).
  """
  @spec load(Path.t()) :: t()
  def load(path) do
    {map, _} = Code.eval_file(path)
    dir = Path.dirname(path)

    here = fn
      p when is_binary(p) ->
        beside = Path.join(dir, p)
        if Path.type(p) == :relative and dir != "." and File.exists?(beside), do: beside, else: p

      other ->
        other
    end

    map
    |> Map.new(fn
      {key, list} when key in [:files, :ebin] and is_list(list) -> {key, Enum.map(list, here)}
      {:props, p} -> {:props, here.(p)}
      other -> other
    end)
    |> new()
  end

  @doc """
  A scenario from a map of its options, checked: unknown options and
  bounds raise, as do process names that the TLA+ side uses itself.
  """
  @spec new(t() | map()) :: t()
  def new(%__MODULE__{} = s), do: s

  def new(map) when is_map(map) do
    s = struct!(__MODULE__, map)
    names = Keyword.keys(s.servers) ++ Keyword.keys(s.statems) ++ Keyword.keys(s.clients)

    for name <- names do
      text = Atom.to_string(name)

      # Names become TLA+ constants, so they must not collide with the
      # runtime's own identifiers (mostly one-letter parameters). "x_y"
      # would be a *typed* TLC model value, which cannot be compared with
      # values of other kinds.
      unless text =~ ~r/^[a-z][a-zA-Z0-9]+$/ and text not in @reserved and
               not (text =~ ~r/^(x|spawned)\d+$/) do
        raise ArgumentError,
              "process name #{inspect(name)} must be at least two characters, match [a-z][a-zA-Z0-9]+ and not be reserved"
      end
    end

    if names != Enum.uniq(names), do: raise(ArgumentError, "duplicate process names")

    for name <- s.keep_alive, name not in Keyword.keys(s.clients) do
      raise ArgumentError, "keep_alive: #{inspect(name)} is not a client"
    end

    # The name becomes a directory under _gla/runs that is deleted and
    # recreated for each run.
    unless to_string(s.name) =~ ~r/^[A-Za-z0-9][A-Za-z0-9_-]*$/ do
      raise ArgumentError,
            "scenario name #{inspect(s.name)} must match [A-Za-z0-9][A-Za-z0-9_-]*"
    end

    # a bound that is misspelt would be ignored, and the default used
    case Map.keys(s.bounds) -- Map.keys(@default_bounds) do
      [] ->
        :ok

      unknown ->
        raise ArgumentError,
              "unknown bounds #{inspect(unknown)}; the bounds are #{inspect(Map.keys(@default_bounds))}"
    end

    unless s.floats in [nil, :fractions],
      do: raise(ArgumentError, "floats: is nil or :fractions, got #{inspect(s.floats)}")

    %{s | bounds: Map.merge(@default_bounds, s.bounds), name: to_string(s.name)}
  end
end
