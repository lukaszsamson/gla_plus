defmodule GlaPlus.Laws do
  @moduledoc """
  Laws that a library ships for the code of its users.

  A law is a scenario with its property: plain data. A library can
  therefore offer them without depending on GLA+ — a function that takes
  the user's module and returns scenarios, with the properties as
  Elixir functions of the library's own:

      defmodule MyLib.GlaLaws do
        @doc "What every implementation of MyLib.Worker has to keep."
        def scenarios(worker) do
          [
            %{
              name: "mylib_two_callers",
              modules: [MyLib.Server, worker],
              servers: [server: {MyLib.Server, []}],
              clients: [
                callerA: {worker, :run, [{:pid, :server}]},
                callerB: {worker, :run, [{:pid, :server}]}
              ],
              finally: [{__MODULE__, :nothing_lost}],
              checks: [:one_outcome]
            }
          ]
        end

        def nothing_lost(view), do: view.state.server.done == 2
      end

  and the user, in a test of a project that has GLA+ as a dependency:

      test "my worker keeps MyLib's laws" do
        GlaPlus.Laws.check!(MyLib.GlaLaws.scenarios(MyApp.Worker))
      end

  The modules are read from the compiled code of the project and its
  dependencies. See the guide "Scenarios and properties" for what a
  scenario and a property function are.

  ## Laws for programs on several nodes

  Some laws are the same for every program that runs on more than one
  node, and need only be told what to look at. They are given here as
  entries for `finally:`, `invariants:` and `observe:`:

      %{...,
        nodes: [left: [:lshard, :lcl], right: [:rshard, :rcl]],
        invariants: [GlaPlus.Laws.at_most_one({MyProps, :leader?}, left: :lshard, right: :rshard)],
        finally: [
          GlaPlus.Laws.ends_linked([:left, :right]),
          GlaPlus.Laws.converges({MyProps, :members}, left: :lshard, right: :rshard)
        ]}

    * `converges/3`: at the end, every instance is observed the same;
    * `at_most_one/3`, `exactly_one/3`: a predicate of the instances;
    * `ends_linked/1`: the run ends with the nodes linked;
    * `live_owner_kept/4`, `owners/3`: a key a living process was seen
      to hold is still one such process's on every instance;
    * `holders_alive/3`: no instance names a process that has ended as
      a holder (a fence between the incarnations of a node);
    * `partition_heals/3`: the scenario with a process that takes a link
      and makes it again;
    * `covers_partition/2`, `covers_node_down/1`: entries for `cover:`,
      what some state of the runs must have been (a partition, a node
      that is stopped), so that a law does not pass because the
      situation it is about never came.

  An entry is `{GlaPlus.Laws.Distributed, :function, arguments}`: a
  property function that is called with the view and the arguments. A
  counterexample has that function as its `property`
  (`"GlaPlus.Laws.Distributed.converges/4"`) and what it was given in
  its `reason`. The checks by name `:no_stale_incarnation` and
  `:no_dead_pids_in_tables` (`checks:`) go with them.

  Every one of them looks at the view, which is one state. None says
  "eventually": a law of the end of a run is about runs that end, with
  what the scenario made happen before.
  """

  alias GlaPlus.Check

  defmodule Error do
    @moduledoc "Raised by `GlaPlus.Laws.check!/2`: the results of the laws that do not hold."
    defexception [:message, :results]
  end

  @doc "Runs every scenario; `{name, result}` for each."
  @spec run([map()]) :: [{String.t(), Check.t()}]
  def run(scenarios) when is_list(scenarios) do
    for scenario <- scenarios do
      scenario = GlaPlus.Scenario.new(scenario)
      {scenario.name, Check.run(scenario)}
    end
  end

  @doc """
  Runs every scenario and raises `GlaPlus.Laws.Error` unless each one
  passes. A pass counts only if every state within the bounds was
  explored; `exhaustive: false` takes any pass. What a random search
  (`search: {:random, ...}`) found nothing in is `:no_violation_found`,
  not a pass, and does not hold either way; nor does `:not_covered` (an
  entry of `cover:` or `cover_finally:` that no run reached).
  """
  @spec check!([map()], keyword()) :: [{String.t(), Check.t()}]
  def check!(scenarios, opts \\ []) do
    results = run(scenarios)

    failed =
      Enum.reject(results, fn {_name, r} ->
        r.kind == :pass and (r.exhaustive or opts[:exhaustive] == false)
      end)

    if failed != [] do
      raise Error,
        results: failed,
        message:
          "#{length(failed)} of #{length(results)} laws do not hold:\n\n" <>
            Enum.map_join(failed, "\n\n", fn {name, r} -> "== #{name}\n" <> Check.format(r) end)
    end

    results
  end

  ## Laws for programs on several nodes

  alias GlaPlus.Laws.Distributed

  @typedoc """
  The instances a law is about, one for each node: `[left: :lshard,
  right: :rshard]`. The instance is what the law's function is called
  with, most often the name of a process of the scenario. A node can
  have several entries. An instance of a node that is stopped
  (`GlaPlus.Node.stop/1`) is left out, as long as the node is down. In a
  scenario without `nodes:` write `nil` for the node (`[nil: :one, nil:
  :two]`).

  The names are checked when the scenario is made
  (`GlaPlus.Scenario.new/1`), since a misspelt one would make the law
  pass: a node that is not one of `nodes:` has no link, and a law of
  linked nodes says nothing about it. Every node must be one of the
  scenario's; an instance of `:state` must be a server or a gen_statem,
  one of `:result` a process, and an atom given to a function a process
  too, on the node it is listed under. An instance that is not an atom
  (`{:shard, :left}`) is the function's own and is given to it as it
  is.
  """
  @type instances :: [{node() | nil, term()}]

  @typedoc """
  How one instance is observed: `{Module, :function}`, called as
  `Module.function(view, instance)`; `:state` for `view.state[instance]`
  and `:result` for `view.result[instance]`.
  """
  @type observer :: {module(), atom()} | :state | :result

  @typedoc """
  `when:` of a law. `:linked` (the default): the law says nothing about a
  state in which two of the nodes of its instances that are up have no
  link (`view.links`). `:always`: it is about every state it is asked in.
  """
  @type law_option :: {:when, :linked | :always}

  @doc """
  Agreement at the end: an entry for `finally:` that holds when every
  instance is observed with the same value.

      finally: [GlaPlus.Laws.converges({MyProps, :members}, left: :lshard, right: :rshard)]

      def members(view, shard), do: Enum.sort(view.state[shard].members)

  It is about the end of a run and nothing before it. With `when:
  :linked` (the default) a run that ends with two of the nodes apart
  passes, whatever they hold; `ends_linked/1` beside it says that no run
  ends so. Instances of a node that is down are not observed.

  That the nodes are linked at the end does not make a program agree:
  what has to have happened before the end (the exchange after a heal, a
  turn of an anti-entropy timer, a read by a client) is for the scenario
  to drive, with its clients' steps and `timer_budgets:`. A run in which
  it did not happen and the instances differ is a counterexample, and it
  says which exchange the agreement depends on.

  What is compared is what the observer returns: return what should be
  equal (a sorted list of members, not a state with the node's own pids
  and counters in it).
  """
  @spec converges(observer(), instances(), [law_option()]) :: GlaPlus.Scenario.law()
  def converges(observe, instances, opts \\ []) do
    {Distributed, :converges, [observer!(observe), instances!(instances), mode!(opts)]}
  end

  @doc """
  At most one: an entry that holds when `Module.function(view,
  instance)` is `true` for at most one instance.

      invariants: [GlaPlus.Laws.at_most_one({MyProps, :leader?}, left: :la, right: :lb)]

      def leader?(view, name), do: match?({:leader, _}, view.state[name])

  The predicate returns `true` or `false`; anything else stops the
  check with an error of the law (`:unsupported`), rather than counting
  as `false`.

  In `invariants:` it is about every state, in `finally:` about the end
  of a run. The default `when: :linked` leaves out the states in which
  the nodes of the instances do not all see each other; `when: :always`
  takes every state. Mind what `:linked` does not excuse: after a heal
  the nodes have their link before the program has done anything about
  it, so an invariant fails there for a program that has two while
  parted, however fast it repairs. For "one again after the heal" use
  the entry in `finally:`, or `exactly_one/3`.
  """
  @spec at_most_one({module(), atom()}, instances(), [law_option()]) :: GlaPlus.Scenario.law()
  def at_most_one(pred, instances, opts \\ []) do
    {Distributed, :at_most_one, [function!(pred), instances!(instances), mode!(opts)]}
  end

  @doc """
  One and no other: as `at_most_one/3`, and the predicate is `true` for
  one instance. In `finally:` it is "one again": after everything the
  scenario did, a leader there is.
  """
  @spec exactly_one({module(), atom()}, instances(), [law_option()]) :: GlaPlus.Scenario.law()
  def exactly_one(pred, instances, opts \\ []) do
    {Distributed, :exactly_one, [function!(pred), instances!(instances), mode!(opts)]}
  end

  @doc """
  An entry for `finally:` that holds when every two of `nodes` that are
  up have a link at the end of the run. It makes the condition of a law
  with `when: :linked` a law of its own: with it, no run passes because
  it ended apart.
  """
  @spec ends_linked([node()]) :: GlaPlus.Scenario.law()
  def ends_linked(nodes) when is_list(nodes) do
    unless nodes != [] and Enum.all?(nodes, &is_atom/1),
      do: raise(ArgumentError, "ends_linked: takes the names of nodes, got #{inspect(nodes)}")

    {Distributed, :ends_linked, [nodes]}
  end

  @doc """
  A live owner is kept: an entry for `finally:`.

      finally: [
        GlaPlus.Laws.live_owner_kept({MyProps, :registered}, {MyProps, :owner}, a: :areg, b: :breg)
      ]

      # what the run saw: the registrations that were answered :ok
      def registered(view) do
        for {name, {:ok, {:registered, key}}} <- Map.to_list(view.result), do: {key, name}
      end

      # who holds the key on an instance, at the end
      def owner(view, registry, key), do: Map.get(view.state[registry].names, key)

  `claims` is `Module.function(view)`: a list of `{key, owner}`, the
  holdings that the run recorded. `holder` is `Module.function(view,
  instance, key)`: who holds the key on that instance at the end, or
  `nil`. An owner is a pid or the name of a process of the scenario.

  The law: for every key with a claim of a process that is alive at the
  end, every instance names one of the processes that claimed it and are
  alive. A key that is nobody's, or somebody else's, while its owner
  lives is a counterexample; `owners/3` as `observe:` shows who has it.

  What it rests on, and cannot see:

    * the view is one state, the last. That a process held a key at an
      earlier moment is known only from what a process of the scenario
      kept and returned (an answer `:ok` to a registration); `claims`
      reads it from `view.result` or a server's state. A holding nobody
      recorded is not protected;
    * a claim that was given up on purpose is for `claims` to leave out;
    * of two live processes that claimed one key (a conflict that was
      decided) either may hold it: the law does not say which, only that
      it is one of them, the same or not on each instance (`converges/3`
      says the same);
    * a claimant that ended is no claimant: a client has to be in
      `keep_alive` to stay one after it returned.
  """
  @spec live_owner_kept({module(), atom()}, {module(), atom()}, instances(), [law_option()]) ::
          GlaPlus.Scenario.law()
  def live_owner_kept(claims, holder, instances, opts \\ []) do
    {Distributed, :live_owner_kept,
     [function!(claims), function!(holder), instances!(instances), mode!(opts)]}
  end

  @doc """
  Holders are alive: an entry for `finally:` (or `invariants:`).

      finally: [GlaPlus.Laws.holders_alive({MyProps, :holders}, a: :acl, b: :bcl3)]

      # the pids the instance has as owners and claimants
      def holders(view, client), do: ...

  `holders` is `Module.function(view, instance)`: a list of pids (or
  names of processes of the scenario) that the instance has as holders
  of something. The law: each of them is alive. A process of a node
  that was stopped has ended, so after a node halts and starts again
  this says that nothing an earlier incarnation's processes held is
  still held for them on the instances.

  It sees what `holders` returns and nothing else: a holder in a table
  the function does not read is not looked at. `checks:
  [:no_stale_incarnation]` searches every row of the tables of living
  processes for a pid of a stopped node without being told where.
  """
  @spec holders_alive({module(), atom()}, instances(), [law_option()]) :: GlaPlus.Scenario.law()
  def holders_alive(holders, instances, opts \\ []) do
    {Distributed, :holders_alive, [function!(holders), instances!(instances), mode!(opts)]}
  end

  @doc """
  For `cover:`: a state in which the nodes `a` and `b` are both up and
  have no link (`view.links`).

      cover: [GlaPlus.Laws.covers_partition(:left, :right)]

  With it, a law that is about what a partition does cannot pass
  because no run had one: such a check is `:not_covered`. It sees the
  link and nothing else; that the program noticed is for a predicate
  of its own.
  """
  @spec covers_partition(node(), node()) :: GlaPlus.Scenario.law()
  def covers_partition(a, b) when is_atom(a) and is_atom(b) and a != b,
    do: {Distributed, :covers_partition, [a, b]}

  def covers_partition(a, b),
    do:
      raise(
        ArgumentError,
        "covers_partition: takes two different nodes, got #{inspect(a)} and #{inspect(b)}"
      )

  @doc """
  For `cover:`: a state in which `node` is stopped (`view.down`,
  `GlaPlus.Node.stop/1`).

      cover: [GlaPlus.Laws.covers_node_down(:right)]

  That a node started again is not in the view (`view.down` is about
  one state); a predicate of your own of the processes of `restart:`
  (`view.alive`, `view.result`) says it.
  """
  @spec covers_node_down(node()) :: GlaPlus.Scenario.law()
  def covers_node_down(node) when is_atom(node), do: {Distributed, :covers_node_down, [node]}

  @doc """
  For `observe:`, what `live_owner_kept/4` compares, so that the ends of
  the runs (`terminals`) say who held what: `[{key, live claimants,
  [{instance, holder}]}]`.
  """
  @spec owners({module(), atom()}, {module(), atom()}, instances()) :: GlaPlus.Scenario.law()
  def owners(claims, holder, instances) do
    {Distributed, :owners, [function!(claims), function!(holder), instances!(instances)]}
  end

  @doc """
  The scenario with a partition that heals: a process more, on the node
  `from`, that calls `Node.disconnect/1` for each of `to` and then
  `Node.connect/1` for each, at any moment of the run.

      scenario
      |> GlaPlus.Laws.partition_heals({:left, :right})
      |> GlaPlus.Check.run()

  `cut` is `{from, to}` with `to` a node or a list of nodes (`{:a, [:b,
  :c]}` leaves a alone and b and c linked). Options: `name:` the name of
  the process (default `:netsplit`), `pause:` milliseconds it sleeps
  between the cut and the heal (default 0: the heal can follow at once;
  under `clock: :quiet` a pause lets everything else come to rest while
  the nodes are apart).

  It is a client like one the scenario could list itself, and nothing
  else: the links go and come as `Node.disconnect/1` and
  `Node.connect/1` make them in the model. So with `auto_connect: true`
  (the default) a message sent while apart makes the link again before
  the process does; a cut that lasts needs `auto_connect: false`. The
  cut comes at every moment the other processes leave it, which
  multiplies the states. What the program does to repair itself after
  the heal, and that it gets the time to (a timer's turn), stays the
  scenario's to drive.
  """
  @spec partition_heals(map(), {node(), node() | [node()]}, keyword()) :: map()
  def partition_heals(scenario, {from, to}, opts \\ []) when is_map(scenario) do
    to = List.wrap(to)
    name = Keyword.get(opts, :name, :netsplit)
    pause = Keyword.get(opts, :pause, 0)
    nodes = Map.get(scenario, :nodes, [])

    case Keyword.keys(opts) -- [:name, :pause] do
      [] -> :ok
      unknown -> raise ArgumentError, "partition_heals: unknown options #{inspect(unknown)}"
    end

    unless is_integer(pause) and pause >= 0,
      do: raise(ArgumentError, "partition_heals: pause: is milliseconds, got #{inspect(pause)}")

    unless Keyword.keyword?(nodes) and to != [] and from not in to and
             Enum.all?([from | to], &Keyword.has_key?(nodes, &1)) do
      raise ArgumentError,
            "partition_heals: {from, to} names different nodes of the scenario's nodes: #{inspect(Keyword.keys(nodes))}, got #{inspect({from, to})}"
    end

    clients = Map.get(scenario, :clients, [])

    if Keyword.has_key?(clients, name),
      do: raise(ArgumentError, "partition_heals: the scenario has a client #{inspect(name)}")

    scenario
    |> Map.put(:clients, clients ++ [{name, {Distributed, :cut_and_heal, [to, pause]}}])
    |> Map.put(:nodes, Keyword.update!(nodes, from, &(&1 ++ [name])))
    |> Map.put(:modules, Enum.uniq(Map.get(scenario, :modules, []) ++ [Distributed]))
  end

  defp function!({m, f} = fun) when is_atom(m) and is_atom(f), do: fun

  defp function!(other),
    do:
      raise(ArgumentError, "a law takes a function as {Module, :function}, got #{inspect(other)}")

  defp observer!(how) when how in [:state, :result], do: how
  defp observer!(other), do: function!(other)

  defp instances!(instances) do
    unless is_list(instances) and instances != [] and
             Enum.all?(instances, &match?({node, _} when is_atom(node), &1)) do
      raise ArgumentError,
            "a law takes its instances as [node: instance, ...] (nil for no node), got #{inspect(instances)}"
    end

    instances
  end

  defp mode!(opts) do
    case Keyword.keys(opts) -- [:when] do
      [] -> :ok
      unknown -> raise ArgumentError, "unknown options #{inspect(unknown)} of a law"
    end

    case Keyword.get(opts, :when, :linked) do
      mode when mode in [:linked, :always] -> mode
      other -> raise ArgumentError, "when: is :linked or :always, got #{inspect(other)}"
    end
  end
end
