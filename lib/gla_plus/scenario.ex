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

  `{:pid, name}` in arguments stands for that process's pid. Names listed in
  `registered` can also be reached as atoms. `properties` are temporal
  formulas (for refinement checks). `allow_crash: true` drops the generic
  NoCrash invariant, for scenarios where an exit is an expected outcome. `observe: true` requires the
  property module to define `TerminalObs`.
  """

  defstruct name: nil,
            files: [],
            modules: [],
            servers: [],
            clients: [],
            registered: [],
            bounds: %{},
            props: nil,
            invariants: [],
            properties: [],
            allow_crash: false,
            observe: false,
            timeout: 300

  @default_bounds %{max_mailbox: 4, min_int: -8, max_int: 8}

  def load(path) do
    {map, _} = Code.eval_file(path)
    new(map)
  end

  def new(%__MODULE__{} = s), do: s

  def new(map) when is_map(map) do
    s = struct!(__MODULE__, map)
    names = Keyword.keys(s.servers) ++ Keyword.keys(s.clients)

    for name <- names, not (Atom.to_string(name) =~ ~r/^[a-z][a-zA-Z0-9]*$/) do
      # "x_y" would be a *typed* TLC model value, which cannot be compared
      # with values of other kinds.
      raise ArgumentError, "process name #{inspect(name)} must match [a-z][a-zA-Z0-9]*"
    end

    if names != Enum.uniq(names), do: raise(ArgumentError, "duplicate process names")
    %{s | bounds: Map.merge(@default_bounds, s.bounds), name: to_string(s.name)}
  end
end
