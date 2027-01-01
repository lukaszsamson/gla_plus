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
    * `agreed_owner/4`: every instance names the same owner, a living
      process and one of those that may own;
    * `at_most_once/2`: what the scenario counts as done is not more
      than was asked for, also when a caller asks again;
    * `at_most_once_per_request/2`: each effect has a distinct request id;
    * `acknowledged_writes_survive/2`: each confirmed write is still present;
    * `requests_accounted_for/2`: each request has exactly one reply or error;
    * `result_in/2`: a process's result is one of those listed;
    * `live_workers/2`: how many processes started during the run are alive;
    * `linearizable/3`: up to four operations, completed or pending,
      agree with a sequential reference;
    * `demand_respected/1`: each batch fits the outstanding demand for its tag;
    * `cleanup_on_return/2`: a client returns without leaving resources in use;
    * `resources_in_use/2`: a cover for acquisition before cleanup;
    * `no_events_after_cancel/1`: no events arrive after cancellation takes effect;
    * `delivery_accounted_for/3`: each accepted event is delivered or explicitly dropped once;
    * `read_your_writes/1`: reads reflect all earlier confirmed writes by that client to that key;
    * `causal_delivery/1`: each delivery follows its dependencies at that recipient;
    * `eventually_recovered/2`: every failed probe is followed by success within the next `bound` probes;
    * `monotonic_reads/1`: no client reads an older version of a key;
    * `exclusive_execution/1`: no two active operations use the same key;
    * `bounded_concurrency/2`: active operations stay within a shared limit;
    * `waiters_released/2`: each queued attempt has one terminal outcome;
    * `resources_released/2`: a completed operation left no monitor, timer,
      process, late reply, ... behind (`covers_operation/1`: one completed);
    * `no_orphan_workers/3`: every living process that the run started is
      some owner's child, and no owner has a child that is dead
      (`covers_workers/2`: an owner had one);
    * `membership_consistent/4`: a watcher's snapshot of a membership, with the
      joins and leaves it was told of after it, is the membership once nothing
      is on its way (`covers_membership/4`: one was told something);
    * `no_stale_routing/2`: a request that began after a handoff does not go
      to the old owner;
    * `no_resurrection/2`: a withdrawn version is absent at the moment asked;
    * `clean_handoff/3`: every accepted request was completed or handed on once;
    * `fenced_writes/1`: each accepted write met the fence recorded at acceptance;
    * `fenced_in_order/1`: the tokens accepted for a resource never decrease;
    * `answered_agrees/3`: what a caller was answered agrees with the
      server; a caller that was told `nodedown` or timed out is not
      held to anything (`covers_unanswered/4`: both happened);
    * `answered/1`: entries for `leads_to:` (experimental), a call that a
      server took is answered, or its caller has ended;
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

  `repair_equivalent?/2` is not an entry: it compares the observed ends
  of two checks that have been run.

  Every one of them looks at the view, which is one state. But for
  `answered/1` none says "eventually": a law of the end of a run is about
  runs that end, with what the scenario made happen before.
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

  @doc """
  Compares the sets of observations at the end of two exhaustive checks.

      Laws.repair_equivalent?(journal, snapshot)

  Run the same workload through two recovery paths. Use the same
  `observe:` function to return the inputs and the logical state that
  should agree, omitting details such as which path was used. Use
  `cover_finally:` on each side to check that the repair was reached.

  Raises if either check did not pass exhaustively or has no completed
  observations in Elixir terms. The order of exploration does not matter.
  """
  @spec repair_equivalent?(Check.t(), Check.t()) :: boolean()
  def repair_equivalent?(left, right), do: observations!(left) == observations!(right)

  defp observations!(%Check{
         kind: :pass,
         exhaustive: true,
         elixir_terminals: true,
         terminals: [_ | _] = ends
       }),
       do: MapSet.new(ends)

  defp observations!(%Check{kind: kind}) do
    raise ArgumentError,
          "repair_equivalent? needs an exhaustive pass with observed ends, got #{inspect(kind)}"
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
  An agreed, living owner: an entry for `finally:` (or `invariants:`).

      finally: [
        GlaPlus.Laws.agreed_owner({MyProps, :owner}, [:ca, :cb], [left: :na, right: :nb], key: :k)
      ]

      # who the registry names as the owner of the key: a pid, the name
      # of a process of the scenario, or nil
      def owner(view, registry, key), do: Map.get(view.state[registry].names, key)

  `holder` is `Module.function(view, instance)`, or with `key:`
  `Module.function(view, instance, key)`: who that instance names as the
  owner. `among` is the processes of the scenario that may be the owner,
  by name, or `:any` for any process (one started during the run has no
  name to list).

  The law, at the moments its mode applies (`when:` as `exactly_one/3`:
  `:linked`, the default, says nothing while two of the nodes of the
  instances that are up have no link; `:always` takes every state):

    * every instance of a node that is up names the same process;
    * that process is alive;
    * it is one of `among`.

  It is `converges/3` of the owner together with "the agreed value is a
  living process". Each part fails alone somewhere the others pass:
  instances that agree on a process that has ended pass `converges/3`,
  and instances that each name one owner, but not the same one, pass an
  `exactly_one/3` asked of each instance.

  What it does not say:

    * "nobody" is no owner: instances that all return `nil` fail. The
      law is for the moments an owner has to be there, so `finally:` is
      its usual place; as an invariant it fails in the first state,
      before anybody registered;
    * with no instance on a node that is up it holds;
    * it does not say which of `among` is the owner, nor that the owner
      knows (ask the owner's own state with a function of yours);
    * a client that has returned has ended: an owner that is a client
      has to be in `keep_alive`;
    * as every law here it is about one state. In `finally:` it is about
      the runs that end, after what the scenario made happen.
  """
  @spec agreed_owner({module(), atom()}, [atom()] | :any, instances(), keyword()) ::
          GlaPlus.Scenario.law()
  def agreed_owner(holder, among, instances, opts \\ []) do
    mode = mode!(opts, [:when, :key])
    key = if Keyword.has_key?(opts, :key), do: {:key, opts[:key]}, else: :no_key

    unless among == :any or (is_list(among) and among != [] and Enum.all?(among, &is_atom/1)) do
      raise ArgumentError,
            "agreed_owner: takes the processes that may be the owner by name ([:ca, :cb]), or :any, got #{inspect(among)}"
    end

    {Distributed, :agreed_owner, [function!(holder), key, among, instances!(instances), mode]}
  end

  @doc """
  At most once: an entry for `invariants:` (or `finally:`).

      invariants: [GlaPlus.Laws.at_most_once({MyProps, :entries}, 1)]

      # what the ledger has added (nil before init/1 has returned)
      def entries(view), do: view.state.ledger || []

  `effects` is `Module.function(view)`: what was done, as a number or as
  a list (its length counts, repetitions included: `[10, 10]` is two).
  `requests` is how many different requests the scenario makes: a
  number, or `Module.function(view)` that returns a number or a list
  (the different elements count: a request that was sent twice is one).

  The law: the effects are not more than the requests. Nothing else is
  needed for the caller that asks again: after `nodedown` or a timeout a
  caller does not know whether the server did what it asked, and a
  second request for the same thing is a second effect unless the server
  can tell that it is the same (a request id). The scenario has to have
  that caller and the lost reply in it (a process that takes the link
  away, a call with a timeout); `covers_unanswered/4` or a predicate of
  your own in `cover:` says that it came.

  What it does not say:

    * that anything was done: no effect at all passes (that is "at least
      once", a law of the end of a run, for a function of your own or
      `answered_agrees/3`);
    * which request an effect belongs to: two effects of one request and
      none of another are two of two;
    * anything about effects the function does not count.

  A value that is no number and no list stops the check with an error of
  the law (`:unsupported`).
  """
  @spec at_most_once({module(), atom()}, non_neg_integer() | {module(), atom()}) ::
          GlaPlus.Scenario.law()
  def at_most_once(effects, requests) do
    requests =
      case requests do
        n when is_integer(n) and n >= 0 ->
          n

        {m, f} when is_atom(m) and is_atom(f) ->
          {m, f}

        other ->
          raise ArgumentError,
                "at_most_once: the requests are a number (0 or more) or {Module, :function}, got #{inspect(other)}"
      end

    {Distributed, :at_most_once, [function!(effects), requests]}
  end

  @doc """
  Each effect belongs to a request and no request takes effect twice.

      Laws.at_most_once_per_request({Ledger, :applied_ids}, {Ledger, :requested_ids})

  Both functions take the view and return lists of request ids. Repeated
  requests count once. Missing effects are allowed. Use in `invariants:`
  with a record of all requests issued and effects applied so far, or
  in `finally:` with what the callers returned.

  The duplicate comes from a caller that asks again because it did not
  get an answer (a timeout, `nodedown`): the scenario has to let that
  happen (`bounds: %{max_call_timeouts: 1}` for a call with a timeout)
  and `cover_finally:` can say that a retry came.
  `test/step133_write_laws_test.exs` has a ledger that applies every
  request it is given and one that remembers the ids it applied.

  What it cannot see:

    * an effect that is not in the list `effects` returns: the ids have
      to be what the server applied (its state, a journal), not what
      the caller believes;
    * two effects of different ids that are one request in the caller's
      mind: a retry under a new id is a new request to this law;
    * an id that `requests` lists but was never sent; and, as every law
      here, the past: in `invariants:` both lists are what the state
      holds at that moment.
  """
  @spec at_most_once_per_request({module(), atom()}, {module(), atom()}) :: GlaPlus.Scenario.law()
  def at_most_once_per_request(effects, requests) do
    {Distributed, :at_most_once_per_request, [function!(effects), function!(requests)]}
  end

  @doc """
  At most one operation at a time executes under each key.

      def active(view), do: view.state.ledger || []

      invariants: [Laws.exclusive_execution({Client, :active})]

  The function of the view returns one key per active operation. For a
  worker pool this can be the pid of the worker in use. Keep duplicates:
  if two operations use the same worker, its pid must appear twice. A
  map from key to owner would hide one of them.

  Observe entry and exit inside the protected code. A lock table that
  forgets a holder on restart cannot tell whether the holder is still
  executing. Use `invariants:` to catch overlap before either operation
  finishes, and `cover:` to check that the list can be nonempty.
  """
  @spec exclusive_execution({module(), atom()}) :: GlaPlus.Scenario.law()
  def exclusive_execution(active), do: {Distributed, :exclusive_execution, [function!(active)]}

  @doc """
  At most `limit` operations are active at once.

      def active(view), do: view.state.pool || []

      invariants: [Laws.bounded_concurrency({Client, :active}, 2)]

  `active` returns a list with one entry per operation admitted and not
  yet released. Repetitions count. Exclude queued requests and idle
  workers. The view also has `view.states`, the last callback state of
  each living server by pid, including servers started during the run.

  This checks the recorded activity at each step. An operation that
  enters and leaves inside one step cannot be seen.

  If `active` returned `[]` in every state, the check is no pass but
  `:not_covered`, and its reason begins with `vacuous:`. (Not with the limit
  0, which asks for just that.) A pass does not say that the limit was ever
  reached: use a cover that reaches capacity.

  In `finally:` the law is refused with an `ArgumentError`. The operations
  are over by then.
  """
  @spec bounded_concurrency({module(), atom()}, non_neg_integer()) :: GlaPlus.Scenario.law()
  def bounded_concurrency(active, limit) when is_integer(limit) and limit >= 0,
    do: {Distributed, :bounded_concurrency, [function!(active), limit]}

  def bounded_concurrency(_, _),
    do: raise(ArgumentError, "bounded_concurrency: expected a non-negative integer limit")

  @doc """
  Each queued attempt has one terminal outcome at the end of a finite run.

      finally: [Laws.waiters_released({Client, :waiters}, {Client, :outcomes})]

  `waiters` returns the list of all admitted waiter ids, including those
  that have since left. Give every retry its own id. `outcomes` returns
  a list of `{id, :reply}`, `{id, :cancelled}` or `{id, :died}`. An error
  reply counts. Record cancellation only on confirmation and death
  only when observed. A local timeout alone proves neither.

  Repeated ids, missing or extra outcomes and unknown tags fail. The
  callbacks supply the evidence. Record admission independently of
  release and cover a real wait. The law requires no FIFO order, says
  nothing about infinite runs and cannot detect leftover queue entries
  unless the scenario checks them separately.

  If `waiters` returned `[]` at every end of a run, the check is no pass but
  `:not_covered`, and its reason begins with `vacuous:`.
  """
  @spec waiters_released({module(), atom()}, {module(), atom()}) :: GlaPlus.Scenario.law()
  def waiters_released(waiters, outcomes),
    do: {Distributed, :waiters_released, [function!(waiters), function!(outcomes)]}

  @doc """
  Nothing that an operation made is still there once the operation is over.

      GlaPlus.Operation.run(:fetch, fn -> Client.fetch(server) end)

      invariants: [Laws.resources_released([:fetch])],
      cover: [fetched: Laws.covers_operation(:fetch)]

  The checks by name (`:no_leftover_monitors`, `:no_stray_messages`, ...) look
  at the end of a run. This law is about one **operation** of one process: the
  code between two marks that the program makes (`GlaPlus.Operation`). It is
  over when it returned, raised, threw or exited, which is also how a call
  that timed out ends. An operation in which the process is killed is not
  over, and the law says nothing of it.

  A **leftover** is something the process made in the operation, and still
  has:

  | Kind | Still there |
  |---|---|
  | `:monitors`, `:aliases` | a monitor or an active alias of the process |
  | `:timers` | a timer it started that has not fired and that `read_timer` still finds: not one for a pid whose process has ended, but one for a name, also a name that nobody has |
  | `:links` | a link it made |
  | `:processes` | a living process it started, itself: `spawn`, `start_link`. One that a supervisor started for it is the supervisor's |
  | `:tables` | an ETS table it created and still owns (not one it gave away) |
  | `:names` | a name it gave to a process that was there before, or an entry in a `Registry` |
  | `:messages` | a message in its mailbox with a reference that the operation made (also inside the value of a reply or in what a function has kept: a late reply, a `DOWN`, the message of `:erlang.start_timer/3`), of a timer that the operation started (that very message, not an equal one), or the `EXIT` of a process it linked to |

  `names` is `:all` or a list; an operation named `{tag, key}` is meant by its
  tag too. Options:

    * `allow:` kinds that may be left (`[:timers]`), or `{operation, kind}`;
    * `keep:` `{Mod, :function}`, called with the view, returns what is left on
      purpose, as pids, references, names or tables: a worker that the
      process's state holds now.

  In `invariants:` it holds in every state from the end of the operation on:
  also a process that is told to end and has not yet is a leftover then, and a
  late message that something takes out of the mailbox afterwards. In
  `finally:` it is about what is left when the run has ended.

  What it cannot see: a message without a reference of the operation (`{:done,
  value}` sent by a process that was asked); what another process made for the
  operation; process flags, `:global` locks, persistent terms and the
  dictionary. A process that has ended has nothing left but the processes it
  started, so a client whose last operation is asked about has to be in
  `keep_alive:`. A program without a mark passes: use `covers_operation/1`.
  """
  @spec resources_released(:all | [term()], keyword()) :: GlaPlus.Scenario.law()
  def resources_released(names \\ :all, opts \\ []) do
    names = operations!(:resources_released, names)
    options!(:resources_released, opts, [:allow, :keep])
    allow = Keyword.get(opts, :allow, [])
    kinds = GlaPlus.Operation.kinds()

    unless is_list(allow) and
             Enum.all?(allow, fn
               {_operation, kind} -> kind in kinds
               kind -> kind in kinds
             end) do
      raise ArgumentError,
            "resources_released: allow: takes kinds (#{inspect(kinds)}) or {operation, kind}, got #{inspect(allow)}"
    end

    keep = Keyword.get(opts, :keep)
    {GlaPlus.Operation, :released, [names, allow, keep && function!(keep)]}
  end

  @doc """
  Every worker has an owner that knows it, and no owner has a dead child.

      # OTP's supervisors: Supervisor, DynamicSupervisor, Task.Supervisor, ...
      finally: [Laws.no_orphan_workers(:supervisor, nil: :sup)],
      cover: [one_ran: Laws.covers_workers(:supervisor, nil: :sup)]

      # a server of your own, that keeps its children in its state
      invariants: [Laws.no_orphan_workers({MyProps, :children}, nil: :pool)]

      def children(view, pool) do
        case view.state[pool] do
          %{children: children} -> Map.keys(children)
          # (init/1 has not returned yet)
          nil -> []
        end
      end

  An **owner** is a process that starts others and has a record of them, by
  which it lists, restarts and stops them. `instances` names the owners: a
  process of the scenario, or a name that a process has registered during the
  run (`[nil: MyApp.Sup]`, with `nodes:` on the node it is listed under). An
  instance that is neither is only an argument of your function.

  `children` says where the record is. `:supervisor` reads the state of an
  OTP supervisor, and of each supervisor among its children, and so on. `{Mod,
  :function}`, called with the view and the instance, returns the pids of the
  children (or names of processes of the scenario). Return what the owner
  *acts* on: if `terminate_child` looks in one table and `which_children` in
  another, it is the first that decides whether a child can be stopped.

  A **worker** is every process that was started during the run, by anybody,
  but for the owners. `keep: {Mod, :function}`, called with the view, returns
  the pids of those that need no owner (a registry, a helper). A process that is
  forgotten there is reported. Clients and servers of the scenario are no
  workers.

  The law, for all owners together:

    * a living worker is the child of at least one owner. One that is not is an
      **orphan**: nobody lists it, restarts it or stops it;
    * the children of each owner are alive. A **dead child** is a record that
      was never removed. (A child that waits for its restart is none.)

  An owner that is dead owns nobody: its living workers are orphans, and your
  function is not asked for its children (`view.state` still has its last state).
  That goes for an owner that is a process of the scenario. For a name registered
  during the run whose process has ended the function is called: read
  `view.registered` and `view.states` there, which have the living only.

  When it is asked:

    * in `finally:`, at the end of a run, when everybody has read their
      messages;
    * in `invariants:`, in every state in which all living owners are at rest: a
      server between two callbacks, with an empty mailbox, and no message, exit
      or `DOWN` on its way to it; nor while the end of a dead owner is on its way
      to somebody, unread, or being answered by a worker in `terminate/2`. So an owner that has started a child and has not
      recorded it yet, or has not heard yet that one has ended, breaks nothing.
      `grace: :none` asks in every state, and fails in that window;
    * with `nodes:` not while two nodes of the owners that are up have no link;
      `when: :always` asks then too.

  The reason of a counterexample names the processes and the steps in which
  they were started or ended.

  With this law the view has three more fields: `registered`, `%{name => pid}`
  of the names registered during the run; `states`, `%{pid => state}` of every
  living server; and `tables`, `%{table => rows}` of the ETS tables, by name or,
  without one, by reference. With `nodes:` the names of processes and tables are
  `{name, node}`.

  What it cannot see:

    * who started a process. A worker is an orphan until some owner has it,
      also if none of them ever knew of it (use `keep:`), and it is nobody's
      orphan if the wrong owner has it, or two have it (`exclusive_execution/1`
      with the children of all owners);
    * that an owner can do what its record promises: it reads the record, and
      stops no child;
    * a child that is told to end, whose record is already gone, and that lives
      for some steps more is an orphan in `invariants:`. Use `finally:` for such
      an owner;
    * a worker with a loop of its own that takes the `EXIT` of its owner and then
      some steps to end is an orphan in `invariants:` for those steps. Use
      `finally:`;
    * a child that a helper starts and tells the owner about later: the owner is
      at rest meanwhile. An owner that is no server is at rest in every
      `receive` without `after`, also in one for the answer to a start;
    * that owners which copy their records to each other agree **after** the copy:
      a copy that waits for a timer has not been made, and all are at rest.
      `finally:` is about the ends that the scenario brings about, after the
      copies that it drives. It says nothing about a run that never ends;
    * no worker at all, or an owner that is never at rest, passes: use
      `covers_workers/2`.
  """
  @spec no_orphan_workers(:supervisor | {module(), atom()}, instances(), keyword()) ::
          GlaPlus.Scenario.law()
  def no_orphan_workers(children, instances, opts \\ []) do
    mode = mode!(opts, [:when, :keep, :grace])
    grace = Keyword.get(opts, :grace, :busy)
    keep = Keyword.get(opts, :keep)

    unless grace in [:busy, :none] do
      raise ArgumentError,
            "no_orphan_workers: grace: is :busy (nothing is asked while an owner is) or :none, got #{inspect(grace)}"
    end

    {Distributed, :no_orphan_workers,
     [children!(children), instances!(instances), keep && function!(keep), grace, mode]}
  end

  @doc """
  For `cover:`, a state in which an owner has a living child that was started
  during the run, so that `no_orphan_workers/3` does not pass because nobody
  started one. The arguments are those of that law.
  """
  @spec covers_workers(:supervisor | {module(), atom()}, instances()) :: GlaPlus.Scenario.law()
  def covers_workers(children, instances),
    do: {Distributed, :covers_workers, [children!(children), instances!(instances)]}

  @doc """
  What a watcher was told of a membership adds up to the membership.

      cover: [told: Laws.covers_membership({MyProps, :news}, {MyProps, :members}, nil: :alice)],
      finally: [Laws.membership_consistent({MyProps, :news}, {MyProps, :members}, nil: :alice)]

      # what the watcher got: {snapshot, notifications, the oldest first}
      def news(view, watcher) do
        case view.state[watcher] do
          %{snapshot: first, told: told} -> {first, Enum.reverse(told)}
          # (no snapshot yet)
          _ -> nil
        end
      end

      # who is in, from the one that decides
      def members(view, _watcher), do: view.state.registry.members

  A **watcher** asks who is in (a group of `:pg`, the subscribers of a topic, the
  children of a supervisor), gets a **snapshot**, and from then on
  **notifications**: `{:join, members}` and `{:leave, members}`, each with a
  list. One that asks again, after a connection was lost say, has
  `{:snapshot, members}` among its notifications: it replaces what the watcher
  had. A member is any term.

  `news` and `members` are called with the view and the watcher, `watchers` is
  `[node: watcher]` (`nil` without `nodes:`). `news` returns `{snapshot,
  notifications}` in the order in which the watcher got them, or `nil` as long as
  it has no snapshot. `members` returns the list of those that are in, or `nil`
  if that is not known (an observer that has not read them yet).

  The law, for each watcher on a node that is up:

    * no member is told as joined that the watcher has already (from the
      snapshot, or a join without a leave after it), and none as left that it does
      not have. In `invariants:` that is asked in every state;
    * once all is **settled**, the snapshot with the notifications applied in
      their order is the membership.

  Options:

    * `ordered:` `false` (the default): the order of the members does not count.
      `true`: it does, and those that join go to the end. `:newest_first`: to the
      front, as in `:pg`;
    * `repeats: true`: a member can be in more than once, as in `:pg`, and has to
      be as often in both. A second join is then no mistake;
    * `when:` `:settled` (the default), or `{Module, :function}`, called with the
      view, that says `true` when the comparison is to be made.

  `:settled` is a state in which every process is at rest (a server between two
  callbacks, another process in a `receive` without `after`, a client that has
  returned) with nothing in its mailbox that it would take, no message or signal is
  on its way, the scopes of `:pg` have handled what they were told, and every two
  nodes that are up are linked. So a notification that is on its way breaks
  nothing. The end of a run is settled, unless it ends with nodes apart.

  The reason of a counterexample names the first notification that does not fit:

      :alice was told in notification 2 that #PID<bob> joined, and had it already
      #PID<bob> is a member, and :alice has not heard of it: neither the snapshot nor a notification has it

  A check in which no watcher was compared with a membership at any end of a run
  (in `invariants:`: in any state) is no pass but `:not_covered`, and its reason
  begins with `vacuous:` and says what was missing: `news` returned `nil`, or
  `members` did, `when:` was never true, or the nodes were still apart.

  With this law the view also has `registered`, `states` and `tables`, as with
  `no_orphan_workers/3`.

  What it cannot see:

    * a member that came and went without a word of either: the sum is right;
    * notifications that the watcher did not write down, or in another order than
      it got them;
    * a watcher that has no snapshot at the end, beside another one that has, or
      one that was told nothing: use `covers_membership/4`;
    * a program that repairs itself at a timer's turn: it is settled before the
      timer fires. Use `finally:`, or a `when:` of your own;
    * nodes that stay apart: add `ends_linked/1`.
  """
  @spec membership_consistent({module(), atom()}, {module(), atom()}, instances(), keyword()) ::
          GlaPlus.Scenario.law()
  def membership_consistent(news, members, watchers, opts \\ []) do
    options!(:membership_consistent, opts, [:ordered, :repeats, :when])
    ordered = Keyword.get(opts, :ordered, false)
    repeats = Keyword.get(opts, :repeats, false)

    unless ordered in [false, true, :newest_first] do
      raise ArgumentError,
            "membership_consistent: ordered: is false, true (who joins goes to the end) or :newest_first, got #{inspect(ordered)}"
    end

    unless is_boolean(repeats) do
      raise ArgumentError,
            "membership_consistent: repeats: is true or false, got #{inspect(repeats)}"
    end

    {Distributed, :membership_consistent,
     [
       function!(news),
       function!(members),
       instances!(watchers),
       ordered,
       repeats,
       settled!(:membership_consistent, opts)
     ]}
  end

  @doc """
  For `cover:` or `cover_finally:`, a state in which `membership_consistent/4`
  compares a watcher that was told something after its snapshot with a membership
  that is known. The arguments are those of that law; of its options only `when:`.
  """
  @spec covers_membership({module(), atom()}, {module(), atom()}, instances(), keyword()) ::
          GlaPlus.Scenario.law()
  def covers_membership(news, members, watchers, opts \\ []) do
    options!(:covers_membership, opts, [:when])

    {Distributed, :covers_membership,
     [
       function!(news),
       function!(members),
       instances!(watchers),
       settled!(:covers_membership, opts)
     ]}
  end

  defp settled!(law, opts) do
    case Keyword.get(opts, :when, :settled) do
      :settled ->
        :settled

      {m, f} when is_atom(m) and is_atom(f) ->
        {m, f}

      other ->
        raise ArgumentError,
              "#{law}: when: is :settled or {Module, :function}, got #{inspect(other)}"
    end
  end

  @doc """
  A request that began after its key had changed hands does not go to the old
  owner.

      # {:ask, key} is the name of the operation
      GlaPlus.Operation.run({:ask, key}, fn -> GenServer.call(lookup(key), :work) end)

      def owners(view), do: for {{MyRegistry, key}, pid} <- view.names, do: {key, pid}

      invariants: [Laws.no_stale_routing({MyProps, :owners}, operations: [:ask])]

  `owners` is called with the view and returns `[{key, pid}]`: who owns each
  key now. The model notes what it returned in every state. A process is a
  **retired** owner of a key when it was returned for it in some state, and now
  is dead or is not returned for it any more. One that is returned for the key
  again, and is alive, is no retired owner from then on.

  A **request** is an operation (`GlaPlus.Operation`) named `{tag, key}`, with
  the lookup inside it. The handoff is **confirmed** for a request when the old
  owner was retired before the operation began: whatever the request looked up,
  it did so after the change. The law is broken when, in such an operation, its
  process sends a message, a cast or a call to that old owner, which then gets
  it if it is alive (`taken`) or never does if it is dead (`lost`).

  A request that began before the handoff is not held to anything, also if it
  looks up the key, or arrives, after it: it was in flight. Neither is one that
  finds no owner and sends nothing.

  Options: `operations:` a list of names or tags (default `:all`);
  `confirmed: :replaced` asks only about requests that began when the key had
  another living owner already (the default, `:retired`, also about those in the
  gap between the two).

  With this law the view has two more fields: `names`, `%{name => pid}` with the
  registered names and, as `{registry, key}`, the entries of unique registries,
  as the registry has them (the pid can be dead); and `tables`, `%{table =>
  rows}` for the ETS tables, by name or, without one, by reference: that is
  where a `PartitionSupervisor` has its children. With `nodes:` they are of all
  nodes together: use the law on one.

  What it cannot see: that an owner lost its key and has it again (a request that
  goes to it is right, though what it knew of the key may be gone); a request that
  another process sends for the operation,
  and a message sent to an old owner that is no part of the request but is sent
  within the operation, which counts as one. It is about where a request goes,
  and not about its answer. One scenario takes one `owners` function.
  """
  @spec no_stale_routing({module(), atom()}, keyword()) :: GlaPlus.Scenario.law()
  def no_stale_routing(owners, opts \\ []) do
    options!(:no_stale_routing, opts, [:operations, :confirmed])
    confirmed = Keyword.get(opts, :confirmed, :retired)

    unless confirmed in [:retired, :replaced] do
      raise ArgumentError,
            "no_stale_routing: confirmed: is :retired or :replaced, got #{inspect(confirmed)}"
    end

    names = operations!(:no_stale_routing, Keyword.get(opts, :operations, :all))
    {GlaPlus.Operation, :routed, [function!(owners), names, confirmed]}
  end

  @doc """
  For `cover:`, a state in which a living process has completed the operation
  `name` (or one named `{name, key}`), so that `resources_released/2` does not
  pass because the operation never came to its end.
  """
  @spec covers_operation(term()) :: GlaPlus.Scenario.law()
  def covers_operation(name), do: {GlaPlus.Operation, :completed, [name]}

  @doc """
  Each distinct request id has exactly one reply or error.

      Laws.requests_accounted_for({Client, :requests}, {Client, :answers})

  Use in `finally:`. The functions return the ids issued (a retry uses
  the same id) and a list of `{id, {:ok, value}}` or `{id, {:error, reason}}`.
  Record the final answer per logical request. An error accounts for the
  request even if the server applied it. This checks finished runs only.
  """
  @spec requests_accounted_for({module(), atom()}, {module(), atom()}) :: GlaPlus.Scenario.law()
  def requests_accounted_for(requests, answers) do
    {Distributed, :requests_accounted_for, [function!(requests), function!(answers)]}
  end

  @doc """
  The named process has one of the listed results in the current state.

      Laws.result_in(:alice, [{:ok, :started}, {:ok, {:error, :full}}])

  Compare the whole entry in `view.result`, including its `{:ok, value}`
  or `{:exit, reason}` wrapper. A process may also be `:running`.
  Allowing an exit here does not exempt it from the crash check.
  """
  @spec result_in(atom(), [term()]) :: GlaPlus.Scenario.law()
  def result_in(name, allowed) do
    unless is_atom(name) and valid_results?(allowed) do
      raise ArgumentError,
            "result_in takes a process name and a nonempty list of {:ok, value}, {:exit, reason} or :running"
    end

    {Distributed, :result_in, [name, allowed]}
  end

  defp valid_results?([_ | _] = results) do
    not List.improper?(results) and
      Enum.all?(results, fn
        :running -> true
        {kind, _} when kind in [:ok, :exit] -> true
        _ -> false
      end)
  end

  defp valid_results?(_), do: false

  @doc """
  The number of live processes started during the run equals a count
  or falls in an inclusive range.

      invariants: [Laws.live_workers(0..2, skip: 1)],
      cover: [busy: Laws.live_workers(2, skip: 1)],
      finally: [Laws.live_workers(0)]

  Counts every live entry of `view.started`, across all nodes. The
  initial processes of the scenario are outside this list. Use `skip: n`
  only when the first n starts are known helpers. A helper still occupies
  its position after exiting. Before all n starts the count is zero.
  """
  @spec live_workers(non_neg_integer() | Range.t(), keyword()) :: GlaPlus.Scenario.law()
  def live_workers(count, opts \\ []) do
    {low, high} =
      case count do
        n when is_integer(n) and n >= 0 ->
          {n, n}

        first..last//1 when first >= 0 and first <= last ->
          {first, last}

        _ ->
          raise ArgumentError, "live_workers takes a nonnegative count or increasing unit range"
      end

    skip =
      case opts do
        [] -> 0
        [skip: n] when is_integer(n) and n >= 0 -> n
        _ -> raise ArgumentError, "live_workers accepts only skip: n with a nonnegative integer"
      end

    {Distributed, :live_workers, [low, high, skip]}
  end

  @type resource :: :monitors | :timers | :workers

  @doc """
  As an invariant, checks cleanup from the moment a kept client returns.
  In `finally:` only the end of the run is checked, when a forgotten
  timer might already have fired or a worker exited on its own.

      keep_alive: [:owner],
      cover: [busy: Laws.resources_in_use(:owner, [:monitors, :timers, :workers])],
      cover_finally: [cancelled: Laws.result_in(:owner, ok: :cancelled)],
      invariants: [Laws.cleanup_on_return(:owner, [:monitors, :timers, :workers])]

  The client must stay alive and return successfully. Select one or more
  resources that must be absent after any return, including cancellation:

    * `:monitors` checks the client's entries in the model's monitor
      set. It excludes remote monitor requests still in transit, aliases
      and DOWN messages.
    * `:timers` checks timers the client started, regardless of destination,
      using the model's `read_timer` test. A timer whose message is in
      flight or already delivered is no longer pending.
    * `:workers` checks **all** processes started during the run, as in
      `live_workers(0)`. The view does not attribute starts to a client.

  Use `quiescent_mailboxes/1` separately to check for late messages.
  Use covers to require acquisition and the return paths of interest.

  `resources_released/2` is about one marked operation and has more kinds of
  resources (links, tables, names, late messages). This law needs no mark in
  the program. It is not that law with the whole client function as the
  operation:

  | | this law | `resources_released/2` |
  |---|---|---|
  | a client that exits or is killed | broken | what it left, if anything, of an operation that is over |
  | living processes | all started in the run, by anybody | those that the process started itself |
  | a monitor still on its way to another node | does not count yet | counts |
  """
  @spec cleanup_on_return(atom(), [resource()]) :: GlaPlus.Scenario.law()
  def cleanup_on_return(name, resources), do: resource_law!(:cleanup_on_return, name, resources)

  @doc """
  For `cover:`, the named client is alive with at least one of **each**
  selected resource in use at the same time. See `cleanup_on_return/2`
  for what is counted.
  """
  @spec resources_in_use(atom(), [resource()]) :: GlaPlus.Scenario.law()
  def resources_in_use(name, resources), do: resource_law!(:resources_in_use, name, resources)

  defp resource_law!(law, name, resources) do
    unless is_atom(name) and is_list(resources) and resources != [] and
             not List.improper?(resources) and resources -- [:monitors, :timers, :workers] == [] do
      raise ArgumentError,
            "#{law} takes a client name and a nonempty selection of :monitors, :timers and :workers without duplicates"
    end

    {Distributed, law, [name, resources]}
  end

  @doc """
  The named processes are alive with empty mailboxes at the end of a run.

      Laws.quiescent_mailboxes([:pool, :alice])

  Use in `finally:` with `keep_alive:` for clients whose messages matter.
  Only messages already delivered to those processes are checked.
  """
  @spec quiescent_mailboxes([atom()]) :: GlaPlus.Scenario.law()
  def quiescent_mailboxes(names) do
    {Distributed, :quiescent_mailboxes, [callers!(:quiescent_mailboxes, names)]}
  end

  @doc """
  Every acknowledged write is present at the end of the run.

      Laws.acknowledged_writes_survive({Ledger, :confirmed}, {Ledger, :retained})

  Both functions take the view and return lists of write ids. Use a unique
  id per write, including its version when a key can be overwritten. For
  `finally:` after a restart or a healed partition, read acknowledgements
  from the callers and retained writes from the recovered server.

  `retained` has to be what the server that was started again holds,
  loaded from what survived (a disk process, a table with an heir,
  another node), not what a caller remembers. The loss is a crash
  between the acknowledgement and the durable write: the scenario has
  to have the crash (a process that kills the server, a node that
  stops) and the restart. `test/step133_write_laws_test.exs` has a
  server that answers before it writes to disk and one that writes
  first.

  What it cannot see: a write that was acknowledged and then legitimately
  overwritten or deleted fails unless `retained` counts it (give each
  write an id of its own and let `retained` say which are still
  accounted for); a write that is present but with another value passes
  unless the id carries the value.
  """
  @spec acknowledged_writes_survive({module(), atom()}, {module(), atom()}) ::
          GlaPlus.Scenario.law()
  def acknowledged_writes_survive(acknowledged, retained) do
    {Distributed, :acknowledged_writes_survive, [function!(acknowledged), function!(retained)]}
  end

  @doc """
  No withdrawn version is present after recovery.

      Laws.no_resurrection({Replica, :withdrawn}, {Replica, :present})

  Both functions take the view and return lists of ids. Include a
  generation or version in each id so that registering the same key
  again is allowed. `test/step145_repair_laws_test.exs` has two replicas
  whose anti-entropy brings back a key that was deleted, and the same
  with tombstones.

  What it cannot see: the law is asked of one state. In `finally:` an
  entry that came back and was removed again before the end passes; in
  `invariants:` it is asked in every state, but only of what `present`
  returns there. An id without a generation cannot tell a resurrection
  from a legitimate re-registration: the same id registered again
  fails.
  """
  @spec no_resurrection({module(), atom()}, {module(), atom()}) :: GlaPlus.Scenario.law()
  def no_resurrection(withdrawn, present),
    do: {Distributed, :no_resurrection, [function!(withdrawn), function!(present)]}

  @doc """
  Each client sees nondecreasing versions of each key.

      Laws.monotonic_reads({Replica, :reads})

  The function takes the view and returns a list of `{client, key,
  integer_version}` in observation order. Reads of different clients
  may be interleaved. `test/step145_repair_laws_test.exs` has a reader
  of two replicas that reads an older version from the second, and one
  that asks the second for at least what it saw.

  What it cannot see: it is only as good as the list the program
  records. A read the client did not record, a version that is not the
  one the client was given, or a list in another order than the reads
  says nothing; the order is the order of the list, not of time.
  """
  @spec monotonic_reads({module(), atom()}) :: GlaPlus.Scenario.law()
  def monotonic_reads(reads), do: {Distributed, :monotonic_reads, [function!(reads)]}

  @doc """
  Each batch fits the outstanding demand for its tag.

  Return a list of `{:ask, tag, count}`, `{:events, tag, ids}` and
  `{:cancel, tag}` in observation order. Counts are nonnegative integers. Each
  batch consumes one credit per id. Cancellation retires the tag and all its
  credits.
  """
  @spec demand_respected({module(), atom()}) :: GlaPlus.Scenario.law()
  def demand_respected(history) do
    {Distributed, :demand_respected, [function!(history)]}
  end

  @doc """
  No events arrive after cancellation takes effect.

  Uses the same history as `demand_respected/1`, without checking credits.
  Record cancellation at the agreed delivery boundary, with a fresh tag for
  each new subscription.
  """
  @spec no_events_after_cancel({module(), atom()}) :: GlaPlus.Scenario.law()
  def no_events_after_cancel(history) do
    {Distributed, :no_events_after_cancel, [function!(history)]}
  end

  @doc """
  Each accepted event is delivered or explicitly dropped once.

  Each callback returns event ids. Even accepted ids must be unique. For
  fan-out use one id per recipient. Check in `finally:` after draining.
  """
  @spec delivery_accounted_for({module(), atom()}, {module(), atom()}, {module(), atom()}) ::
          GlaPlus.Scenario.law()
  def delivery_accounted_for(accepted, delivered, dropped) do
    {Distributed, :delivery_accounted_for,
     [function!(accepted), function!(delivered), function!(dropped)]}
  end

  @doc """
  Reads reflect all earlier confirmed writes by that client to that key.

  Return `{:write, client, key, version}` and `{:read, client, key,
  version}` in observation order. Versions must be comparable integers that
  increase on successive writes to the key.
  """
  @spec read_your_writes({module(), atom()}) :: GlaPlus.Scenario.law()
  def read_your_writes(history) do
    {Distributed, :read_your_writes, [function!(history)]}
  end

  @doc """
  Each delivery follows its dependencies at that recipient.

  Return `{recipient, id, predecessor_ids}` in delivery order. The scenario
  supplies the dependency lists. This checks order only, allowing duplicate or
  missing deliveries.
  """
  @spec causal_delivery({module(), atom()}) :: GlaPlus.Scenario.law()
  def causal_delivery(history) do
    {Distributed, :causal_delivery, [function!(history)]}
  end

  @doc """
  Every failed probe is followed by success within the next `bound` probes.

  Use in `finally:` with a list of `:up` and `:down` observations of one
  service. A trailing failure fails even if the bound is not exhausted. An
  empty list passes. This checks a finite history and assumes no fairness.
  """
  @spec eventually_recovered({module(), atom()}, pos_integer()) :: GlaPlus.Scenario.law()
  def eventually_recovered(history, bound) when is_integer(bound) and bound > 0 do
    {Distributed, :eventually_recovered, [function!(history), bound]}
  end

  def eventually_recovered(_, _), do: raise(ArgumentError, "expected a positive probe bound")

  @doc """
  Every call that a server took is answered, or its caller has ended: the
  entries of `leads_to:` for the callers of each server.

      %{..., leads_to: GlaPlus.Laws.answered(server: [:alice, :bob])}

  Servers (a GenServer or a gen_statem) and callers are processes that the
  scenario names. It is about whole runs, also of those that never end, as
  `leads_to:` is (experimental; see there which runs are fair).

    * Each request is asked for by itself: the answer to another call, of the
      same caller or of another one, does not count for it.
    * A call is one the caller waits in, `GenServer.call/3` or
      `:gen_statem.call/3`, not a request of `send_request`. The server has
      taken it when it is no longer in its mailbox; an event that a
      gen_statem postpones is taken. Of a call that waits in the mailbox,
      or is lost before it gets there, the law says nothing.
    * It is answered when a reply to it is on its way to the caller that
      waits for it, or in its mailbox. Which process sends it does not matter.
    * A call that timed out is not answered, also if the server had not taken
      it yet, or answers it later. A timeout is not certain, so a call that is
      never answered has a counterexample without one too.
    * When the caller has ended, for any reason, nothing is owed to it. To
      see a call of a client that catches the exit and then ends, keep the
      client (`keep_alive:`).
    * A server that ends without an answer breaks the law if the caller
      stays, whether or not something starts another server. So does a cut
      between the taking and the answer.
    * A caller none of whose calls is ever taken, or times out, makes the
      check `:not_covered`.
    * Without another process that goes on, a call that waits for ever is
      reported as `Deadlock`, which every check looks for.

  The reason of a counterexample names the request: who made it, in which
  step, and whether it timed out, ended otherwise or waits for ever.
  """
  @spec answered([{atom(), [atom()]}]) :: [{GlaPlus.Scenario.law(), GlaPlus.Scenario.law()}]
  def answered(servers) do
    unless Keyword.keyword?(servers) and servers != [] and
             Enum.all?(servers, fn {_, callers} ->
               is_list(callers) and callers != [] and Enum.all?(callers, &is_atom/1)
             end) do
      raise ArgumentError,
            "answered/1 takes the callers of each server, as in [server: [:alice, :bob]], got #{inspect(servers)}"
    end

    for {server, callers} <- servers, caller <- callers do
      {{Distributed, :call_taken, [server, caller]},
       {Distributed, :call_answered, [server, caller]}}
    end
  end

  @doc """
  The replies in a history agree with some sequential execution that
  respects real time. For `finally:`, with up to four operations.

      Laws.linearizable({Counter, :history}, 0, {Counter, :step})

  `history.(view)` returns a list of `{start, finish, request, reply}`
  for a completed operation and `{start, :pending, request}` for one
  that has no reply (its call timed out, its caller crashed or was told
  `nodedown`). Use distinct integer event positions from one common
  sequence, for instance `:erlang.unique_integer([:monotonic,
  :positive])` immediately before and after each operation on one node.
  Counters on different nodes cannot be compared. An empty history
  passes.

  Starting at `initial`, the pure function `step.(state, request)` returns
  `{expected_reply, next_state}`. It must handle every request in every
  reachable state. Overlapping calls may occur in either order. A
  pending operation may take effect at any point after its start, or
  never; its reply is not compared. Malformed histories raise an error,
  and so does one with more than four operations (pending ones count):
  the search tries at most 24 orders.

  What it cannot see: the history has to be complete. An operation that
  is left out is one that never happened, so a call that timed out but
  took effect has to be listed as pending. Left out, a correct history
  can be rejected and a wrong one accepted: a read of 1 after a put of
  1 that timed out but was applied, `[{3, 4, :read, 1}]` against the
  initial 0, is rejected; `[{1, :pending, {:put, 1}}, {3, 4, :read, 1}]`
  passes. A caller that crashed before it recorded anything cannot be
  listed by the history function at all: record the start before the
  call, somewhere that outlives the caller. `test/step137_linearizable_test.exs`
  has both recordings of a put with a timeout.
  """
  @spec linearizable({module(), atom()}, term(), {module(), atom()}) :: GlaPlus.Scenario.law()
  def linearizable(history, initial, step) do
    {Distributed, :linearizable, [function!(history), initial, function!(step)]}
  end

  @doc """
  Every accepted request was completed or handed on exactly once.

      Laws.clean_handoff({Jobs, :accepted}, {Jobs, :completed}, {Jobs, :taken_over})

  Each function takes the view and returns a list of request ids. Use
  `finally:` after shutdown. Repeated acceptances of the same id count as
  one logical request. Count a handoff when the successor has taken
  responsibility for the work. Count completions at the original worker
  only. An unknown id in either list fails the check.

  The lists have to be what the processes did: the ids the clients were
  told were accepted, the completions a process outside the worker saw
  (a sink, a journal), the ids the successor was given in the stop.
  `test/step136_handoff_test.exs` has a worker stopped while it works
  that loses the job in progress, one that hands on a job it has done,
  and one that does neither.

  What it cannot see: it does not check that the successor finishes the
  work it was handed, only that it was handed. And since an acceptance
  repeated counts once, accepted `[:a, :a]` with completed `[:a]`
  passes: a job accepted twice and done once is one job to this law.
  """
  @spec clean_handoff({module(), atom()}, {module(), atom()}, {module(), atom()}) ::
          GlaPlus.Scenario.law()
  def clean_handoff(accepted, completed, handed_on) do
    {Distributed, :clean_handoff,
     [function!(accepted), function!(completed), function!(handed_on)]}
  end

  @doc """
  Each accepted write carries a token at least as large as the fence in
  force when the server accepted it. The function takes the view and
  returns a list of `{token, fence_at_acceptance}` pairs of integers.
  Record the fence at acceptance so a later election cannot invalidate
  a legitimate earlier write.

      Laws.fenced_writes({Ledger, :accepted})

  What it cannot see: it compares each pair on its own and trusts the
  fence the server recorded. A server that records a wrong fence passes:
  `[{2, 0}, {1, 0}]`, token 2 accepted and then the stale token 1, each
  with a recorded fence of 0, holds. `fenced_in_order/1` needs no
  recorded fence and fails there.
  """
  @spec fenced_writes({module(), atom()}) :: GlaPlus.Scenario.law()
  def fenced_writes(accepted), do: {Distributed, :fenced_writes, [function!(accepted)]}

  @doc """
  The tokens accepted for each resource never decrease in the order they
  were accepted.

      Laws.fenced_in_order({Store, :accepted})

      # {resource, token}, oldest acceptance first
      def accepted(view), do: Enum.reverse(view.state.store.log)

  The function takes the view and returns a list of `{resource, token}`,
  the token an integer, in acceptance order. A write with a token below
  one already accepted for the same resource is a stale owner's write
  that got through. Equal tokens pass (one owner writing twice).

  Resources are told apart by their terms: two entries are about the
  same resource when their first elements are equal (`==`). Tokens of
  different resources are not compared, so a store with one fence for
  everything returns the same resource for every write (`{:all,
  token}`), and one with a fence per key returns the key.

  Unlike `fenced_writes/1` it does not trust a fence the server
  recorded: it sees what was accepted and in which order. What it
  cannot see: an order that is not the store's (the list has to be the
  order of acceptance, recorded where the store accepted), a write that
  the list leaves out, and a token that is not the one the writer was
  given. `test/step133_write_laws_test.exs` has two owners of one
  resource, a store that checks the token, one that keeps the fence and
  does not enforce it, and one that records the writer's token as the
  fence, which `fenced_writes/1` cannot tell from a correct store.
  """
  @spec fenced_in_order({module(), atom()}) :: GlaPlus.Scenario.law()
  def fenced_in_order(accepted), do: {Distributed, :fenced_in_order, [function!(accepted)]}

  @doc """
  An answer agrees with the server; no answer says nothing: an entry for
  `finally:` (or `invariants:`).

      finally: [GlaPlus.Laws.answered_agrees({MyProps, :outcome}, {MyProps, :agrees?}, [:alice])]

      # what the caller came to know, from what it returned
      def outcome(view, caller) do
        case Map.get(view.result, caller) do
          {:ok, {:ok, n}} -> {:answered, n}
          {:ok, {:exit, _nodedown_or_timeout}} -> :unknown
          _ -> :pending
        end
      end

      # whether the server's state is what the answer says
      def agrees?(view, _caller, n), do: view.state.counter >= n

  `outcome` is `Module.function(view, caller)`, with one of

    * `{:answered, answer}`: the caller holds something to be so (the
      server's reply, or whatever the caller concluded and returned);
    * `:unknown`: the caller was told `nodedown`, or its call timed out,
      and it concluded nothing;
    * `:pending`: it has not returned.

  `agrees` is `Module.function(view, caller, answer)`: `true` when the
  server's state is what the answer says, `false` otherwise. `callers`
  is a list of names of processes of the scenario.

  The law: for every caller that is `{:answered, answer}`, `agrees` is
  true. A caller that is `:unknown` is held to nothing, because nothing
  is known to it: the request may have been lost, or handled and the
  reply lost. So a caller that turns `nodedown` into "it was not done"
  (or "it was done") has to be `{:answered, ...}` with that conclusion
  in your `outcome`, and the law has a counterexample for it: the run
  where the server did the other. The law sees what `outcome` makes of
  the caller's result and nothing else of what the caller believes.

  What it does not say:

    * that an `:unknown` happened, or that both things happened behind
      it: `covers_unanswered/4` in `cover:` asks for each;
    * that a caller is answered at all;
    * as an invariant it is asked in every state, also after another
      caller changed the server: `agrees` has to be something that stays
      true (`>=` for a counter, "my id is in the ledger").

  An outcome that is none of the three, and an `agrees` that returns no
  boolean, stop the check with an error of the law (`:unsupported`).
  """
  @spec answered_agrees({module(), atom()}, {module(), atom()}, [atom()]) ::
          GlaPlus.Scenario.law()
  def answered_agrees(outcome, agrees, callers) do
    {Distributed, :answered_agrees,
     [function!(outcome), function!(agrees), callers!(:answered_agrees, callers)]}
  end

  @doc """
  For `cover:`: a state in which one of `callers` is `:unknown` (as
  `outcome` of `answered_agrees/3` says) and `agrees` is true of
  `answer` for it.

      cover: [
        done: GlaPlus.Laws.covers_unanswered({MyProps, :outcome}, {MyProps, :agrees?}, [:alice], 1),
        not_done: GlaPlus.Laws.covers_unanswered({MyProps, :outcome}, {MyProps, :counter_is?}, [:alice], 0)
      ]

  With the two entries the check says that a caller without an answer
  was seen with the request handled and with it not handled: "knows
  nothing either way" is then something the runs showed, not something
  that is assumed. A check without one of them is `:not_covered`.
  """
  @spec covers_unanswered({module(), atom()}, {module(), atom()}, [atom()], term()) ::
          GlaPlus.Scenario.law()
  def covers_unanswered(outcome, agrees, callers, answer) do
    {Distributed, :covers_unanswered,
     [function!(outcome), function!(agrees), callers!(:covers_unanswered, callers), answer]}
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

  defp children!(:supervisor), do: :supervisor
  defp children!(other), do: function!(other)

  defp operations!(_law, :all), do: :all
  defp operations!(_law, [_ | _] = names), do: names

  defp operations!(law, other),
    do: raise(ArgumentError, "#{law}: takes :all or a list of operations, got #{inspect(other)}")

  defp options!(law, opts, known) do
    unless Keyword.keyword?(opts) and Keyword.keys(opts) -- known == [],
      do:
        raise(ArgumentError, "#{law}: takes the options #{inspect(known)}, got #{inspect(opts)}")
  end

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

  defp callers!(law, callers) do
    unless is_list(callers) and callers != [] and Enum.all?(callers, &is_atom/1) do
      raise ArgumentError,
            "#{law}: takes the callers as the names of processes ([:alice]), got #{inspect(callers)}"
    end

    callers
  end

  defp mode!(opts, known \\ [:when]) do
    unless Keyword.keyword?(opts),
      do: raise(ArgumentError, "the options of a law are a keyword list, got #{inspect(opts)}")

    case Keyword.keys(opts) -- known do
      [] ->
        :ok

      unknown ->
        raise ArgumentError,
              "unknown options #{inspect(unknown)} of a law; it takes #{inspect(known)}"
    end

    case Keyword.get(opts, :when, :linked) do
      mode when mode in [:linked, :always] -> mode
      other -> raise ArgumentError, "when: is :linked or :always, got #{inspect(other)}"
    end
  end
end
