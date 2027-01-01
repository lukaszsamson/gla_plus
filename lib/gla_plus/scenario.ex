defmodule GlaPlus.Scenario do
  @moduledoc """
  A finite scenario: which processes exist, what the clients do, the bounds
  and the property. Plain data; see `examples/` and the guide "Scenarios
  and properties", which lists every key.

      %{
        name: "example_lost_update",
        files: ["examples/counter/counter.ex"],
        servers: [counter: {Example.Counter, 0}],
        clients: [
          alice: {Example.Client, :increment, [{:pid, :counter}]},
          bob: {Example.Client, :increment, [{:pid, :counter}]}
        ],
        bounds: %{max_int: 2},
        checks: [:one_outcome]
      }

  `ebin` lists directories of already compiled code to load `modules` from
  (for checking a dependency without copying its source).

  `stubs` replaces functions the model cannot or should not run (the
  network, the clock, random numbers) by functions written in Elixir for
  the model: `%{{System, :system_time, 1} => {MyStubs, :system_time}}`. The
  stub has the same arity, is compiled like any other code of the scenario,
  and may use `GlaPlus.Model.choose/1`. Private functions can be replaced
  too. Every replacement is listed among the result's assumptions.

  `app_env: [my_app: [key: value]]` is the application environment that
  `Application.get_env/2,3`, `fetch_env/2` and `fetch_env!/2` read, on
  every node. The environment of the VM that runs the check is not read. A
  key that is not listed has no value: `get_env` gives its default, and the
  result has a line for it among the assumptions; `fetch_env!` stops the
  check.

  A client exits with reason `:normal` when its function returns, as a
  process does: its links and monitors are told and its ETS tables are
  deleted. List a client in `keep_alive` if it stands for a process that
  goes on living (a test process, a supervisor). `expect_exit: [name:
  reason]` declares that a process is meant to end with that exit reason:
  it is then not a crash, and a run in which it happens counts as finished.

  `shared_ets: true` lets processes use each other's ETS tables as the
  BEAM would (protection, `give_away`, heirs). Every use of a table is
  then a step of its own, which costs states; without it a table used by
  a process that does not own it stops the check. Even without this
  option, claiming an ETS name, finding it taken and freeing it by
  deleting the table are separate steps. Private tables also reserve
  their names.

  `ets_select: :both` (the default) explores both endings of a full
  final batch of an unbound hash table scan. `ets_select: :continuation`
  assumes that there is always a continuation in that case. This saves
  states when scanning many keys separately. A pass with this setting
  is never exhaustive.

  `pg_order: :any` (the default) explores every order in which a `:pg`
  scope of OTP 27 or 28 can tell another node its members: n! for n
  members of one group on one node. `pg_order: :by_start` assumes one
  order, the last started process first. The result lists that among its
  assumptions. On OTP 29 the order of the joins is kept, and the option
  changes nothing.

  `ets_steps: :owner` and `yield_after: [{Mod, :fun, arity}]` put ends
  of steps where a process could be killed and there is none by itself
  (crash points). By default a row written by the owner of a table
  and a call of a function do not end a step on their own, so a
  callback that writes two rows is one step and no exit signal comes
  between the rows. With `ets_steps: :owner` every write of a table
  that has an heir (insert, delete, update, a new table, `setopts`,
  `give_away`) ends the step of the process that did it. The heir is
  who can tell: a table without one is gone with its owner, and a kill
  between two writes of it leaves what a kill before the first leaves,
  so it gets no extra steps. With `yield_after:` the return of each listed
  function ends a step (named as the code calls it: with a stub in its
  place, the return of the stub), which is for a server whose requests
  a stub does in the calling process: the boundary is the request, not
  each write. `extra_steps_in: [names]` limits both to those processes
  of the scenario (the default is all of them, with the processes
  started during the run): the steps cost states, and only a process
  that can be killed needs them. Reads are no steps. Writes in code
  that the translator could not cut stay one step, and the result then
  says that it is not exhaustive, as with `shared_ets`.

  `nodes: [a: [:alice], b: [:bob]]` puts the processes on two or three
  nodes. A process of one node can stop another node and start it again
  (`GlaPlus.Node.stop/1`, `start/1`); `restart: [b: [bob2: {Mod, :fun,
  args}]]` lists the processes a node has when it starts again, written
  like clients (they can be in `keep_alive`). An entry is one start: a
  node that starts twice has two entries, in the order of the starts.

  `node_steps: :together` (with `nodes:`) makes fewer states of what one
  node does by itself. What a process does between two uses of a shared
  ETS table is one step where no other process of its node can run before
  it has gone on: the others are dead, have returned, sleep (under
  `clock: :quiet`) or wait for a start on the node. And a step that only
  the process or its node can tell (a new reference, a unique integer, a
  persistent term, a look for a name of the node, a new timer, the start
  of a sleep, a callback of a GenServer that returns `:noreply`) is taken
  before all other steps instead of in every order with them. So is the
  start of a sleep also beside a process of the node that can run (an
  idle server): what the step that ends in the sleep read is looked at
  again in the states that follow. Where no other process of its node
  can run, a process also takes its next message, begins a receive, sends
  to a process of another node and asks for the connected nodes before
  all other steps; the message is then on its way, and arrives at any
  moment as before. The runs and what they end with are the same; the
  states in between are not visited. It is left `:apart` by itself for a
  scenario with a property of every state (`invariants:`, `cover:`, `props:`,
  `refines:`, `properties:`, a check by name that is not about the end of
  a run), with `async_signals`, `lifecycle`, `replay:`, `registry:
  :source` or a clock that is not quiet, and the check is done again with
  the steps apart when the run has a `:global` name or lock, a link
  between processes of two nodes, a node that stops, or a sleep begun
  before all others whose step would have come to something else later.
  The default is
  `:apart`. The option is experimental: that it keeps the ends of runs
  rests on a written argument (in `GlaKernel.tla`) and on tests, not on
  a proof.
  `GLA_NODE_STEPS=1` and `=0` say it for every scenario. A random search
  (`search: {:random, ...}`) always takes the steps apart.

  `{:pid, name}` in arguments stands for that process's pid. Names listed in
  `registered` can also be reached as atoms. `properties` are temporal
  formulas (for refinement checks). `allow_crash: true` drops the generic
  NoCrash invariant for scenarios where an exit is an expected outcome.
  `skip_generic` can drop `"NoCrash"` or `"NoWaitCycle"` by name. Internal
  probes remain enabled. `observe: true` requires the property module to
  define `TerminalObs`.

  `cover:` and `cover_finally:` name what the runs must reach: Elixir
  functions of the view (`t:cover_entry/0`) of which some reachable
  state, or some end of a run, must make each true. A check that would
  pass without that is `:not_covered` (see `GlaPlus.Check`).

  `eventually: [{Mod, :fun}]` names predicates of the view that must be
  true at some state of every run, also of a run that never ends (a
  server with a ticker, a consumer that polls). Only fair runs count: a
  process that can go on does, a message that was sent arrives (between
  two nodes while they are connected), a timer that is due fires. Not
  certain are a cut, a node that stops or starts, and the timeout of a
  call. A run that a bound cuts off is no counterexample.
  `leads_to: [{{Mod, :p}, {Mod, :q}}]` asks of the same runs that each
  state in which `p` is true is followed by one in which `q` is, or is one.
  If no run comes to a state with `p` the check is `:not_covered`. The steps of a
  node are taken apart then, and `search: {:random, ...}` is refused. See
  the guide "Scenarios and properties", "What must happen in the end".
  """

  defstruct name: nil,
            files: [],
            modules: [],
            ebin: [],
            # %{{Mod, :fun, arity} => {StubMod, :fun}}
            stubs: %{},
            # the application environment: [{app, [{key, value}]}]
            app_env: [],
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
            # endings of full final batches of unbound hash table scans
            ets_select: :both,
            pg_order: :any,
            # crash points (see the @moduledoc): :owner -- a write of a
            # table by its owner ends a step; the return of each of these
            # functions ends a step; in these processes only (:all, or names)
            ets_steps: nil,
            yield_after: [],
            extra_steps_in: :all,
            # true: processes go on while the EXIT and DOWN messages of a
            # death are still on their way (by default a death and its
            # consequences are one moment). :all: and ordinary messages
            # inside a node are on their way too (step 200)
            async_signals: false,
            # :together -- with nodes: what a process does between two uses
            # of a shared table is one step where nobody else of its node
            # can run (see GlaAlone in the kernel)
            node_steps: :apart,
            task_stream: :model,
            lifecycle: false,
            nodes: [],
            # the links between the nodes at the start: [{:a, :b}, ...]; nil
            # for all of them
            links: nil,
            # false: no link is made by a send, a monitor or a link (the
            # nodes run with -kernel dist_auto_connect never): what is sent
            # to a node there is no link to is lost
            auto_connect: true,
            # Three nodes normally have independent links and name servers.
            connect_all: false,
            # the processes of a node that starts again (GlaPlus.Node.start/1),
            # an entry for each start: [b: [bob2: {Mod, :fun, args}]]
            restart: [],
            # nil: a float stops the check as unsupported. :fractions: floats
            # are exact fractions, which is not what a double is (0.1 + 0.2
            # == 0.3 holds); a result then holds for that arithmetic only
            floats: nil,
            # :model: Registry is the model written for the checker
            # (GlaPlus.Models.Registry). :source: Elixir's own Registry is
            # translated, with one partition: its supervisor, its
            # partition process and its ETS tables are in the model
            registry: :model,
            registered: [],
            # what a replay of a counterexample on the BEAM is expected to
            # end with (see GlaPlus.Replay): [client: {:ok, value} | {:exit,
            # reason} | :waiting, server: {:state, value}]
            replay: [],
            bounds: %{},
            props: nil,
            invariants: [],
            # properties as Elixir functions that must hold when a run has
            # ended: [{Mod, :fun}]
            finally: [],
            # what the runs must reach (step 116): predicates of the view of
            # which some reachable state (cover) or some end of a run
            # (cover_finally) must make one true; an entry is a law or
            # {name, law}
            cover: [],
            cover_finally: [],
            # predicates of the view that must hold at some state of every
            # fair run (step 192, GlaFair in the kernel)
            eventually: [],
            # pairs of such predicates: in every fair run a state with the
            # first is followed by one with the second, or is one (step 198)
            leads_to: [],
            # generic checks that are asked for by name, see @checks
            checks: [],
            # abstract specifications the model has to refine:
            # [{spec, variables: %{name => {Mod, :fun}}, constants: %{},
            #   invariants: []}], spec a TLX module or the path of a .tla file
            refines: [],
            properties: [],
            allow_crash: false,
            skip_generic: [],
            observe: false,
            timeout: 300,
            # :exhaustive (every run within the bounds), or {:random, runs:
            # N, depth: D, seed: S}: TLC's simulation mode, N random runs of
            # at most D steps; finding nothing is not a pass (see
            # check_search!/1)
            search: :exhaustive,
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

  @typedoc """
  A property as an Elixir function: `{Module, :function}` is called with
  the view, `{Module, :function, args}` with the view and then `args`
  (terms as a process of the scenario is given them, `{:pid, name}`
  included). So one function can be the law of several scenarios, and a
  law can be told which processes it is about (`GlaPlus.Laws`).
  """
  @type law :: {module(), atom()} | {module(), atom(), [arg()]}

  @typedoc """
  An entry of `cover:` or `cover_finally:`: a predicate of the view (a
  `t:law/0`), with a name for the report if it is given as `{name,
  law}` (`retry: {MyProps, :retried}` in a keyword list).
  """
  @type cover_entry :: law() | {atom() | String.t(), law()}

  @type t :: %__MODULE__{
          name: String.t() | nil,
          files: [Path.t()],
          modules: [module()],
          ebin: [Path.t()],
          stubs: %{optional({module(), atom(), arity()}) => {module(), atom()}},
          app_env: [{atom(), [{atom(), term()}]}],
          servers: [{name(), {module(), arg()}}],
          statems: [{name(), {module(), arg()}}],
          clients: [{name(), {module(), atom(), [arg()]}}],
          keep_alive: [name()],
          expect_exit: [{name(), term()}],
          timer_budgets: %{optional(:idle | String.t()) => non_neg_integer()},
          clock: boolean() | :quiet,
          shared_ets: boolean(),
          ets_select: :both | :continuation,
          pg_order: :any | :by_start,
          ets_steps: nil | :owner,
          yield_after: [{module(), atom(), arity()}],
          extra_steps_in: :all | [name()],
          async_signals: boolean() | :all,
          node_steps: :together | :apart | :forced_apart | :forced_near,
          task_stream: :model | :source,
          lifecycle: boolean(),
          nodes: keyword([atom()]),
          links: [{atom(), atom()}] | nil,
          auto_connect: boolean(),
          connect_all: boolean(),
          restart: [{atom(), [{name(), {module(), atom(), [arg()]}}]}],
          floats: nil | :fractions,
          registry: :model | :source,
          registered: [name()],
          replay: keyword(),
          bounds: %{optional(atom()) => integer()},
          props: Path.t() | nil,
          invariants: [String.t() | law()],
          finally: [law()],
          cover: [cover_entry()],
          cover_finally: [cover_entry()],
          eventually: [law()],
          leads_to: [{law(), law()}],
          checks: [atom()],
          refines: [{module() | Path.t(), keyword()}],
          properties: [String.t()],
          allow_crash: boolean(),
          skip_generic: [String.t()],
          observe: boolean() | law(),
          timeout: pos_integer(),
          search:
            :exhaustive
            | {:random,
               [runs: pos_integer(), depth: pos_integer(), seed: non_neg_integer() | nil]},
          translate_timeout: pos_integer(),
          workers: pos_integer() | String.t()
        }

  # Process names become TLA+ constants, so none may be an identifier the
  # hand-written TLA+ uses (operators, parameters, bound variables). The
  # list is read from those files, without their comments and strings.
  @tla_files Path.wildcard(Path.join([__DIR__, "..", "..", "priv", "tla", "*"]))
  for file <- @tla_files, do: @external_resource(file)

  # For new locals in optional checks use gla_ instead of reserving
  # another process name for every scenario.
  @written ~w(ans arg args attempt bs content data from limit msg old pc reason req state type val)
  @generated ~r/^((x|spawned)\d+|gla[A-Z0-9].*)$/

  @reserved @tla_files
            |> Enum.map(&File.read!/1)
            |> Enum.join("\n")
            |> String.replace(~r/\(\*.*?\*\)/s, " ")
            |> String.replace(~r/\\\*.*/, " ")
            |> String.replace(~r/"(?:[^"\\]|\\.)*"/, " ")
            # TLA+ operators such as \cup and \div are not names, either.
            |> String.replace(~r/(?<!\/)\\(?:cap|cup|div|notin|subseteq)\b/, " ")
            # record fields (x.field, [field |-> v]) are not identifiers
            |> String.replace(~r/\.[a-z][a-zA-Z0-9]*/, " ")
            |> String.replace(~r/\b[a-z][a-zA-Z0-9]*\s*\|->/, " ")
            |> then(&Regex.scan(~r/\b[a-z][a-zA-Z0-9]*\b/, &1))
            |> List.flatten()
            |> Kernel.++(~w(self to))
            # what the text that GlaPlus.Emit, Compiler and Check write has
            # beside that: parameters and bound variables (names of `gla`
            # and an upper-case letter: @generated)
            |> Kernel.++(@written)
            |> Enum.uniq()

  # The names a scenario cannot give a process, of those that would be
  # allowed otherwise (test/process_names_test.exs pins them).
  @doc false
  def reserved, do: Enum.sort(Enum.filter(@reserved, &(&1 =~ ~r/^[a-z][a-zA-Z0-9]+$/)))

  # Generic checks a scenario asks for by name (`checks:`).
  @checks [
    :one_outcome,
    :no_stray_messages,
    :no_leftover_processes,
    :no_leftover_monitors,
    :no_leftover_timers,
    :no_leftover_locks,
    :no_dead_pids_in_state,
    :no_dead_pids_in_tables,
    :no_stale_incarnation,
    :permanent_children_alive,
    :restart_intensity,
    :supervisors_alive,
    :no_unexpected_messages
  ]

  @doc "The names `checks:` takes."
  @spec checks() :: [atom()]
  def checks, do: @checks

  @doc false
  def ets_select_limits(%__MODULE__{ets_select: :both}), do: []

  def ets_select_limits(%__MODULE__{ets_select: :continuation}),
    do: ["ets_select: :continuation skips the immediate end of a full unbound hash table scan"]

  # (up to 32 keys a map is in the order of its keys, here pids)
  @doc false
  def pg_order_assumptions(%__MODULE__{pg_order: order}) do
    if order == :by_start and System.otp_release() < "29",
      do: [
        "pg_order: :by_start -- a scope of :pg that tells another node all its members names those of a group in one order, the last started process first: the order of their pids, where the processes of the scenario were started in the order servers, statems, clients and before those they start, no pid number of the node has been used again, and at most 32 processes of the node are members of groups of the scope. The other orders are not explored"
      ],
      else: []
  end

  # the checks by name that look at the end of a run and at nothing else
  @end_checks [
    :one_outcome,
    :no_stray_messages,
    :no_leftover_processes,
    :no_leftover_monitors,
    :no_leftover_locks,
    :no_leftover_timers
  ]

  @doc """
  Whether the steps of one node are taken together in this scenario
  (`node_steps:`, or `GLA_NODE_STEPS`): asked for, and nothing in the
  scenario looks at the states in between or lets a process of a node
  run or end at a moment the kernel does not see (see `GlaAlone` in
  GlaKernel.tla).
  """
  @spec node_steps?(t()) :: boolean()
  def node_steps?(%__MODULE__{} = s) do
    asked =
      case System.get_env("GLA_NODE_STEPS") do
        "1" -> true
        "0" -> false
        _ -> s.node_steps in [:together, :forced_near]
      end

    asked and s.node_steps != :forced_apart and s.nodes != [] and s.async_signals == false and
      not s.lifecycle and
      s.clock in [false, :quiet] and s.props == nil and s.invariants == [] and s.cover == [] and
      s.refines == [] and s.properties == [] and s.replay == [] and
      s.registry == :model and s.checks -- @end_checks == [] and s.eventually == [] and
      s.leads_to == [] and not random?(s) and
      not Enum.any?(s.finally, &match?({GlaPlus.Operation, _, _}, &1))
  end

  @doc """
  Whether, with the steps of a node together, a step that tells another
  node something is taken before all others too (`GlaFarEnd` in
  GlaKernel.tla). Not in the second attempt of a check whose first one
  found that it was too early (`GlaFarOk`).
  """
  @spec far_steps?(t()) :: boolean()
  def far_steps?(%__MODULE__{} = s), do: node_steps?(s) and s.node_steps != :forced_near

  @doc """
  The scenario's properties that are Elixir functions, in the order in
  which they are compiled: `{:always | :finally | :map | :cover |
  :cover_finally | :eventually | :leads_from | :leads_to | :observe, Mod,
  fun, args}` (`:map`: the
  value of a variable of an abstract specification, see `refines:`;
  `:cover` and `:cover_finally`: the entries of `cover:` and
  `cover_finally:`, in the order of `covers/1`; `:leads_from` and then
  `:leads_to`: the two predicates of an entry of `leads_to:`; `:owners`:
  the function that `GlaPlus.Laws.no_stale_routing/2` is given; `:told`: what
  `GlaPlus.Laws.no_orphan_workers/3` or `membership_consistent/4` found, asked
  for the reason of a counterexample only; `:compared` and `:compared_at_end`:
  whether `membership_consistent/4`, `bounded_concurrency/2` or
  `waiters_released/2` of `invariants:` or `finally:` had
  something to check). The function is called with the view and then
  `args`. `:observe` is the last.
  """
  @spec elixir_props(t()) ::
          [
            {:always
             | :finally
             | :map
             | :cover
             | :cover_finally
             | :eventually
             | :leads_from
             | :leads_to
             | :owners
             | :told
             | :compared
             | :compared_at_end
             | :observe, module(), atom(), [arg()]}
          ]
  def elixir_props(%__MODULE__{} = s) do
    for(inv <- s.invariants, not is_binary(inv), do: prop(:always, inv)) ++
      for(law <- s.finally, do: prop(:finally, law)) ++
      for(
        {_spec, opts} <- s.refines,
        {_var, {m, f}} <- Enum.sort(opts[:variables]),
        do: {:map, m, f, []}
      ) ++
      for(
        {_name, at, m, f, args} <- covers(s),
        do: {if(at == :any, do: :cover, else: :cover_finally), m, f, args}
      ) ++
      for(law <- s.eventually, do: prop(:eventually, law)) ++
      Enum.flat_map(s.leads_to, fn {p, q} -> [prop(:leads_from, p), prop(:leads_to, q)] end) ++
      owners_props(s) ++
      told_props(s) ++
      compared_props(s) ++
      case s.observe do
        law when is_tuple(law) -> [prop(:observe, law)]
        _ -> []
      end
  end

  @told %{no_orphan_workers: :orphans, membership_consistent: :misfits}

  @doc false
  # The laws that say what they found, and the function that does.
  def told(law), do: @told[law]

  # (one for each entry of the law, with the same arguments)
  defp told_props(s) do
    for(
      {GlaPlus.Laws.Distributed, law, args} <- s.invariants ++ s.finally,
      found = told(law),
      do: {:told, GlaPlus.Laws.Distributed, found, args}
    )
    |> Enum.uniq()
  end

  # The laws that hold where there is nothing to check, and the function
  # that says whether there was: a pass in which it never said `:compared`
  # is vacuous.
  @compared %{
    membership_consistent: :membership_compared,
    bounded_concurrency: :concurrency_compared,
    waiters_released: :waiters_compared
  }

  # (one for each entry of such a law, with the same arguments)
  defp compared_props(s) do
    for {kind, laws} <- [compared: s.invariants, compared_at_end: s.finally],
        {GlaPlus.Laws.Distributed, law, args} <- laws,
        probe = @compared[law],
        # (a limit of 0 asks that nothing is ever active)
        not match?({:bounded_concurrency, [_, 0]}, {law, args}),
        uniq: true,
        do: {kind, GlaPlus.Laws.Distributed, probe, args}
  end

  # (one function: the model notes what it returned in the states before)
  defp owners_props(s) do
    for(
      {GlaPlus.Operation, :routed, [{m, f} | _]} <- s.invariants ++ s.finally,
      do: {:owners, m, f, []}
    )
    |> Enum.uniq()
    |> case do
      [_, _ | _] = several ->
        raise ArgumentError,
              "GlaPlus.Laws.no_stale_routing: one scenario takes one function of owners, got #{inspect(for {_, m, f, _} <- several, do: {m, f})}"

      one ->
        one
    end
  end

  @doc """
  The entries of `cover:` and then of `cover_finally:`, as `{name, at,
  Mod, fun, args}`: `at` is `:any` (some reachable state) or `:end` (some
  end of a run). The name is the one given (`retry: law`), else the
  function and its arguments as text (`"MyProps.retried"`,
  `"MyProps.installed(:left)"`).
  """
  @spec covers(t()) :: [{atom() | String.t(), :any | :end, module(), atom(), [arg()]}]
  def covers(%__MODULE__{} = s), do: cover_list(s)

  # (without the spec of covers/1: new/1 calls it on a struct whose
  # fields it has not checked yet)
  defp cover_list(s) do
    for {at, entries} <- [any: s.cover, end: s.cover_finally], entry <- entries do
      {name, law} = cover_entry(entry)
      {_kind, m, f, args} = prop(at, law)
      {name, at, m, f, args}
    end
  end

  defp cover_entry({name, law}) when (is_atom(name) or is_binary(name)) and is_tuple(law),
    do: {name, law}

  defp cover_entry(law), do: {law_text(prop(:any, law)), law}

  defp law_text({_kind, m, f, []}), do: "#{inspect(m)}.#{f}"

  defp law_text({_kind, m, f, args}),
    do: "#{inspect(m)}.#{f}(#{Enum.map_join(args, ", ", &inspect/1)})"

  defp prop(kind, {m, f}), do: {kind, m, f, []}
  defp prop(kind, {m, f, args}), do: {kind, m, f, args}

  @doc "Whether `term` is a property as an Elixir function (`t:law/0`)."
  @spec law?(term()) :: boolean()
  def law?({m, f}), do: is_atom(m) and is_atom(f)
  def law?({m, f, args}), do: is_atom(m) and is_atom(f) and is_list(args)
  def law?(_), do: false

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

  A relative path in `files`, `ebin`, `props` or `refines` is looked for next to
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
      {key, list} when key in [:files, :ebin] and is_list(list) ->
        {key, Enum.map(list, here)}

      {:props, p} ->
        {:props, here.(p)}

      {:refines, list} when is_list(list) ->
        {:refines,
         Enum.map(list, fn
           {spec, opts} -> {here.(spec), opts}
           other -> other
         end)}

      other ->
        other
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
    s = with_restarts(struct!(__MODULE__, map))
    names = Keyword.keys(s.servers) ++ Keyword.keys(s.statems) ++ Keyword.keys(s.clients)

    for name <- names do
      text = Atom.to_string(name)

      # Names become TLA+ constants, so they must not collide with the
      # runtime's own identifiers (mostly one-letter parameters). "x_y"
      # would be a *typed* TLC model value, which cannot be compared with
      # values of other kinds.
      unless text =~ ~r/^[a-z][a-zA-Z0-9]+$/ and text not in @reserved and
               not (text =~ @generated) do
        why =
          if text in @reserved or text =~ @generated,
            do: "is a name the model's own TLA+ uses; choose another (callerA, worker1, ...)",
            else: "must be at least two characters and match [a-z][a-zA-Z0-9]+"

        raise ArgumentError, "process name #{inspect(name)} #{why}"
      end
    end

    if names != Enum.uniq(names), do: raise(ArgumentError, "duplicate process names")

    for name <- s.keep_alive, name not in Keyword.keys(s.clients) do
      raise ArgumentError, "keep_alive: #{inspect(name)} is not a client"
    end

    # The name becomes the directory _gla/runs/NAME.OSPID-N of each run
    # and the link _gla/runs/NAME to the latest (GlaPlus.RunDir).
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

    for inv <- s.invariants, not (is_binary(inv) or law?(inv)) do
      raise ArgumentError,
            "invariants: takes names of TLA+ predicates (strings) and Elixir functions ({Module, :function} or {Module, :function, args}), got #{inspect(inv)}"
    end

    for f <- s.finally, not law?(f) do
      raise ArgumentError,
            "finally: takes Elixir functions ({Module, :function} or {Module, :function, args}), got #{inspect(f)}"
    end

    unless is_list(s.eventually) and Enum.all?(s.eventually, &law?/1) do
      raise ArgumentError,
            "eventually: takes a list of Elixir functions ({Module, :function} or {Module, :function, args}), got #{inspect(s.eventually)}"
    end

    unless is_list(s.leads_to) and
             Enum.all?(s.leads_to, fn
               {p, q} -> law?(p) and law?(q)
               _ -> false
             end) do
      raise ArgumentError,
            "leads_to: takes a list of pairs of Elixir functions ({{Module, :function}, {Module, :function}}, each maybe with arguments: {Module, :function, args}), got #{inspect(s.leads_to)}"
    end

    for {key, entries} <- [cover: s.cover, cover_finally: s.cover_finally] do
      unless is_list(entries) and
               Enum.all?(entries, fn
                 {name, law} when is_atom(name) or is_binary(name) ->
                   law?({name, law}) or law?(law)

                 law ->
                   law?(law)
               end) do
        raise ArgumentError,
              "#{key}: takes Elixir functions of the view ({Module, :function} or {Module, :function, args}), each maybe with a name for the report ({name, law}, as in [retry: {MyProps, :retried}]), got #{inspect(entries)}"
      end
    end

    cover_names = for {name, _, _, _, _} <- cover_list(s), do: to_string(name)

    if cover_names != Enum.uniq(cover_names),
      do:
        raise(
          ArgumentError,
          "cover: and cover_finally: name their entries twice: #{inspect(Enum.uniq(cover_names -- Enum.uniq(cover_names)))}; give one a name of its own ({name, law})"
        )

    unless is_boolean(s.observe) or law?(s.observe) do
      raise ArgumentError,
            "observe: is true, false or an Elixir function ({Module, :function} or {Module, :function, args}), got #{inspect(s.observe)}"
    end

    # (a closure cannot be written into the model: a function a law is to
    # call is named, as {Module, :function})
    for law <-
          Enum.reject(s.invariants, &is_binary/1) ++
            s.finally ++
            s.eventually ++
            Enum.flat_map(s.leads_to, &Tuple.to_list/1) ++
            [s.observe] ++ for({_, _, m, f, a} <- cover_list(s), do: {m, f, a}),
        match?({_, _, _}, law),
        {m, f, args} = law,
        not plain?(args) do
      raise ArgumentError,
            "#{inspect(m)}.#{f} is given #{inspect(args)}: the arguments of a law are terms without functions, pids, ports and references ({:pid, name} for the pid of a process of the scenario, {Module, :function} for a function)"
    end

    for entry <- s.refines do
      ok? =
        match?({spec, opts} when (is_atom(spec) or is_binary(spec)) and is_list(opts), entry) and
          is_map(elem(entry, 1)[:variables]) and
          Enum.all?(
            elem(entry, 1)[:variables],
            &match?({v, {m, f}} when is_atom(v) and is_atom(m) and is_atom(f), &1)
          ) and
          Keyword.keys(elem(entry, 1)) -- [:variables, :constants, :invariants] == []

      unless ok? do
        raise ArgumentError,
              "refines: takes {spec, variables: %{name: {Module, :function}}, constants: %{}, invariants: []} with spec a TLX module or the path of a .tla file, got #{inspect(entry)}"
      end
    end

    case s.checks -- @checks do
      [] ->
        :ok

      unknown ->
        raise ArgumentError,
              "unknown checks #{inspect(unknown)}; the checks are #{inspect(@checks)}"
    end

    case s.registered -- names do
      [] ->
        :ok

      unknown ->
        raise ArgumentError,
              "registered: #{inspect(unknown)} are not processes of the scenario; a name the code registers itself needs no entry"
    end

    if s.nodes != [] do
      if s.registry == :source,
        do: raise(ArgumentError, "registry: :source requires a single node")

      unless Keyword.keyword?(s.nodes) and
               length(Enum.uniq(Keyword.keys(s.nodes))) == length(s.nodes) and
               length(s.nodes) in [2, 3] and
               Enum.all?(s.nodes, fn {node, ps} ->
                 node != :nonode@nohost and is_list(ps) and ps != []
               end) and Enum.sort(Enum.concat(Keyword.values(s.nodes))) == Enum.sort(names) do
        raise ArgumentError,
              "nodes: assigns every scenario process once to one of two or three named nodes"
      end
    end

    node_names = Keyword.keys(s.nodes)

    unless is_nil(s.links) or
             (s.nodes != [] and is_list(s.links) and
                Enum.all?(s.links, fn
                  {a, b} -> a != b and a in node_names and b in node_names
                  _ -> false
                end)) do
      raise ArgumentError,
            "links: expects pairs of two different nodes of nodes:, as in [{:a, :b}, {:b, :c}]"
    end

    unless is_boolean(s.auto_connect),
      do: raise(ArgumentError, "auto_connect: expects a boolean")

    if s.nodes == [] and not s.auto_connect,
      do: raise(ArgumentError, "auto_connect: false is about the nodes of nodes:")

    unless is_boolean(s.connect_all),
      do: raise(ArgumentError, "connect_all: expects a boolean")

    if s.connect_all do
      pairs = for {a, b} <- s.links || [], uniq: true, do: Enum.sort([a, b])

      unless length(node_names) == 3 and s.auto_connect and
               (is_nil(s.links) or length(pairs) == 3) do
        raise ArgumentError,
              "connect_all: true requires three initially linked nodes and auto_connect: true"
      end
    end

    unless s.task_stream in [:model, :source],
      do: raise(ArgumentError, "task_stream: expects :model or :source")

    unless s.async_signals in [false, true, :all],
      do:
        raise(
          ArgumentError,
          "async_signals: expects false, true or :all, got #{inspect(s.async_signals)}"
        )

    unless is_boolean(s.lifecycle), do: raise(ArgumentError, "lifecycle: expects a boolean")

    unless s.node_steps in [:together, :apart],
      do: raise(ArgumentError, "node_steps: expects :together or :apart")

    unless s.ets_select in [:both, :continuation],
      do: raise(ArgumentError, "ets_select: expects :both or :continuation")

    unless s.pg_order in [:any, :by_start],
      do: raise(ArgumentError, "pg_order: expects :any or :by_start")

    unless s.ets_steps in [nil, :owner],
      do: raise(ArgumentError, "ets_steps: is nil or :owner, got #{inspect(s.ets_steps)}")

    unless is_list(s.yield_after) and
             Enum.all?(
               s.yield_after,
               &match?({m, f, a} when is_atom(m) and is_atom(f) and a in 0..255, &1)
             ),
           do: raise(ArgumentError, "yield_after: expects a list of {Module, :function, arity}")

    unless s.extra_steps_in == :all or
             (is_list(s.extra_steps_in) and Enum.all?(s.extra_steps_in, &is_atom/1)),
           do: raise(ArgumentError, "extra_steps_in: expects :all or a list of process names")

    check_app_env!(s.app_env)

    unless s.floats in [nil, :fractions],
      do: raise(ArgumentError, "floats: is nil or :fractions, got #{inspect(s.floats)}")

    unless s.registry in [:model, :source],
      do: raise(ArgumentError, "registry: is :model or :source, got #{inspect(s.registry)}")

    if s.registry == :source and not s.shared_ets,
      do:
        raise(
          ArgumentError,
          "registry: :source needs shared_ets: true (a registry is ETS tables that every process reads)"
        )

    check_law_names!(s)

    check_search!(%{s | bounds: Map.merge(@default_bounds, s.bounds), name: to_string(s.name)})
  end

  # The laws of GlaPlus.Laws are told nodes and processes by name. One
  # that is misspelt is a node without a link (a law of linked nodes then
  # says nothing) or a process without a state (every instance is nil,
  # and nils agree): the check would pass for it. So every name a law is
  # given is one of the scenario, and an instance that is a process is
  # on the node it is listed under.
  @instance_laws %{
    converges: 1,
    at_most_one: 1,
    exactly_one: 1,
    live_owner_kept: 2,
    owners: 2,
    holders_alive: 1
  }

  # the laws there are, with the number of their arguments after the
  # view: an entry written as the tuple with a name that is none of
  # them would otherwise be found by the translation, or not at all
  @laws %{
    converges: 3,
    at_most_one: 3,
    exactly_one: 3,
    ends_linked: 1,
    covers_partition: 2,
    covers_node_down: 1,
    live_owner_kept: 4,
    holders_alive: 3,
    owners: 3,
    agreed_owner: 5,
    at_most_once: 2,
    at_most_once_per_request: 2,
    exclusive_execution: 1,
    bounded_concurrency: 2,
    waiters_released: 2,
    requests_accounted_for: 2,
    result_in: 2,
    live_workers: 3,
    cleanup_on_return: 2,
    resources_in_use: 2,
    quiescent_mailboxes: 1,
    acknowledged_writes_survive: 2,
    demand_respected: 1,
    no_events_after_cancel: 1,
    delivery_accounted_for: 3,
    read_your_writes: 1,
    causal_delivery: 1,
    eventually_recovered: 2,
    monotonic_reads: 1,
    no_resurrection: 2,
    linearizable: 3,
    clean_handoff: 3,
    fenced_writes: 1,
    fenced_in_order: 1,
    answered_agrees: 3,
    covers_unanswered: 4,
    no_orphan_workers: 5,
    covers_workers: 2,
    membership_consistent: 6,
    covers_membership: 4,
    # (the two halves of answered/1)
    call_taken: 2,
    call_answered: 2
  }

  defp check_app_env!(app_env) do
    pairs? = fn list ->
      is_list(list) and Enum.all?(list, &match?({name, _} when is_atom(name), &1)) and
        length(Enum.uniq_by(list, &elem(&1, 0))) == length(list)
    end

    unless pairs?.(app_env) and Enum.all?(app_env, fn {_, env} -> pairs?.(env) end) do
      raise ArgumentError,
            "app_env: expects [app: [key: value]], each application and key once, got #{inspect(app_env)}"
    end

    unless constant?(app_env),
      do:
        raise(
          ArgumentError,
          "app_env: a value cannot have a pid, a reference, a port or a function in it, got #{inspect(app_env)}"
        )
  end

  defp constant?([h | t]), do: constant?(h) and constant?(t)
  defp constant?(t) when is_tuple(t), do: constant?(Tuple.to_list(t))
  defp constant?(m) when is_map(m), do: constant?(:maps.to_list(m))

  defp constant?(t),
    do: not (is_pid(t) or is_reference(t) or is_port(t) or is_function(t))

  defp check_law_names!(s) do
    for {kind, GlaPlus.Laws.Distributed, fun, args} <- elixir_props(s),
        kind not in [:told, :compared, :compared_at_end] do
      case Map.get(@laws, fun) do
        arity when arity == length(args) ->
          :ok

        arity when is_integer(arity) ->
          raise ArgumentError,
                "GlaPlus.Laws.#{fun}: the entry has #{length(args)} arguments, the law takes #{arity}; make it with GlaPlus.Laws"

        nil ->
          raise ArgumentError,
                "GlaPlus.Laws: #{inspect(fun)} is not a law; the laws are #{inspect(Enum.sort(Map.keys(@laws)))}"
      end

      case {fun, args} do
        {:agreed_owner, [_holder, _key, among, instances, _mode]} ->
          for name <- List.wrap(among), name != :any, do: law_process!(s, fun, name)

          if is_list(instances),
            do: for(entry <- instances, do: law_instance!(s, fun, :function, entry))

        {fun, [_outcome, _agrees, callers | _]}
        when fun in [:answered_agrees, :covers_unanswered] and is_list(callers) ->
          for name <- callers, do: law_process!(s, fun, name)

        {:bounded_concurrency, [active, limit]} ->
          GlaPlus.Laws.bounded_concurrency(active, limit)

          if kind in [:finally, :cover_finally] do
            raise ArgumentError,
                  "GlaPlus.Laws.bounded_concurrency: use it in invariants:, not in #{kind}: -- the limit holds while operations run, and at the end of a run they are over. To ask that nothing is active at the end, give finally: a function of your own"
          end

        {:eventually_recovered, [_, bound]} when not is_integer(bound) or bound < 1 ->
          raise ArgumentError, "expected a positive probe bound"

        {fun, [server, caller]} when fun in [:call_taken, :call_answered] ->
          law_process!(s, :answered, server)
          law_process!(s, :answered, caller)

        {:result_in, [name, _allowed]} ->
          law_process!(s, fun, name)

        {fun, [name, resources]} when fun in [:cleanup_on_return, :resources_in_use] ->
          # Check hand-written entries as well, especially empty selections.
          apply(GlaPlus.Laws, fun, [name, resources])
          law_process!(s, fun, name)

          unless name in s.keep_alive do
            raise ArgumentError,
                  "GlaPlus.Laws.#{fun}: include client #{inspect(name)} in keep_alive:"
          end

        {:quiescent_mailboxes, [names]} ->
          for name <- names, do: law_process!(s, fun, name)

        # (the name of an owner can be one that is registered during the run)
        {fun, [_children, instances | _]} when fun in [:no_orphan_workers, :covers_workers] ->
          for {node, _owner} <- instances, do: law_owner_node!(s, fun, node)

        # (a watcher is whatever the functions take)
        {fun, [_news, _members, watchers | _]}
        when fun in [:membership_consistent, :covers_membership] ->
          for {node, _watcher} <- watchers, do: law_owner_node!(s, fun, node)

        {:ends_linked, [nodes]} ->
          for node <- List.wrap(nodes), do: law_node!(s, fun, node)

        {fun, nodes} when fun in [:covers_partition, :covers_node_down] and is_list(nodes) ->
          for node <- nodes, do: law_node!(s, fun, node)

        {fun, args} when is_map_key(@instance_laws, fun) and is_list(args) ->
          case Enum.at(args, @instance_laws[fun]) do
            instances when is_list(instances) ->
              observe = if fun == :converges, do: hd(args), else: :function
              for entry <- instances, do: law_instance!(s, fun, observe, entry)

            _ ->
              :ok
          end

        _ ->
          :ok
      end
    end

    :ok
  end

  defp law_node!(s, fun, node) do
    known = Keyword.keys(s.nodes)

    cond do
      known == [] ->
        raise ArgumentError,
              "GlaPlus.Laws.#{fun}: #{inspect(node)} is no node: the scenario has no nodes:"

      node not in known ->
        raise ArgumentError,
              "GlaPlus.Laws.#{fun}: #{inspect(node)} is not a node of the scenario; its nodes are #{inspect(known)}"

      true ->
        :ok
    end
  end

  defp law_owner_node!(%{nodes: []}, _fun, nil), do: :ok
  defp law_owner_node!(s, fun, node), do: law_node!(s, fun, node)

  defp law_process!(s, fun, name) do
    known = Keyword.keys(s.servers) ++ Keyword.keys(s.statems) ++ Keyword.keys(s.clients)

    unless name in known do
      raise ArgumentError,
            "GlaPlus.Laws.#{fun}: #{inspect(name)} is not a process of the scenario; they are #{inspect(known)}"
    end

    :ok
  end

  defp law_instance!(s, fun, observe, {node, instance}) do
    if s.nodes == [] do
      unless is_nil(node) do
        raise ArgumentError,
              "GlaPlus.Laws.#{fun}: the node #{inspect(node)} of #{inspect(instance)}: the scenario has no nodes:, write nil for the node"
      end
    else
      law_node!(s, fun, node)
    end

    with_state = Keyword.keys(s.servers) ++ Keyword.keys(s.statems)
    all = with_state ++ Keyword.keys(s.clients)

    # :state and :result look the instance up in the view by its name; a
    # function is given it as it is: a name of a process (an atom) is
    # checked, anything else ({client, :left}, a number) is the function's
    known =
      case observe do
        :state -> with_state
        :result -> all
        _ when is_atom(instance) -> all
        _ -> nil
      end

    cond do
      known == nil ->
        :ok

      instance not in known ->
        what =
          if observe == :state,
            do: "a process with a state (a server or a gen_statem)",
            else: "a process"

        raise ArgumentError,
              "GlaPlus.Laws.#{fun}: the instance #{inspect(instance)} is not #{what} of the scenario; they are #{inspect(known)}"

      s.nodes != [] and instance not in Keyword.fetch!(s.nodes, node) ->
        {on, _} = Enum.find(s.nodes, fn {_node, ps} -> instance in ps end)

        raise ArgumentError,
              "GlaPlus.Laws.#{fun}: #{inspect(instance)} is on the node #{inspect(on)}, not #{inspect(node)}"

      true ->
        :ok
    end
  end

  defp law_instance!(_s, _fun, _observe, _other), do: :ok

  @random_defaults [runs: 1000, depth: 100, seed: nil]

  @spec refuse_random(String.t(), String.t()) :: no_return()
  defp refuse_random(what, why) do
    raise ArgumentError, "search: {:random, ...} cannot be used with #{what}: #{why}"
  end

  @doc """
  Checks `search:` and returns the scenario with it in its full form.

  `search: {:random, runs: N, depth: D, seed: S}` runs TLC in its
  simulation mode: N runs, each of at most D steps, each step chosen at
  random among the steps that can be taken. Defaults: 1000 runs, depth
  100, and a seed chosen when the check starts (the result says which;
  give it to have the same runs again, with `workers: 1`).

  Finding no violation that way is not a pass (the result is
  `:no_violation_found`). What needs every run is refused with an
  `ArgumentError`: `checks: [:one_outcome]` (that all finished runs end
  alike), `eventually:`, `leads_to:`, temporal `properties:` and `refines:` (GLA+ has
  not checked how TLC's simulation mode treats a temporal formula).
  """
  @spec check_search!(t()) :: t()
  def check_search!(%__MODULE__{search: :exhaustive} = s), do: s

  def check_search!(%__MODULE__{search: {:random, opts}} = s) when is_list(opts) do
    unless Keyword.keyword?(opts) and Keyword.keys(opts) -- [:runs, :depth, :seed] == [] do
      raise ArgumentError,
            "search: {:random, opts} takes runs:, depth: and seed:, got #{inspect(opts)}"
    end

    opts = Keyword.merge(@random_defaults, opts)

    for key <- [:runs, :depth], not (is_integer(opts[key]) and opts[key] > 0) do
      raise ArgumentError,
            "search: {:random, ...} #{key}: is a positive integer, got #{inspect(opts[key])}"
    end

    unless is_nil(opts[:seed]) or (is_integer(opts[:seed]) and opts[:seed] >= 0) do
      raise ArgumentError,
            "search: {:random, ...} seed: is a non-negative integer, got #{inspect(opts[:seed])}"
    end

    if :one_outcome in s.checks,
      do:
        refuse_random(
          "checks: [:one_outcome]",
          "that every finished run ends with the same observation is a statement about all runs, which a random search does not see; check it with search: :exhaustive"
        )

    if s.properties != [],
      do:
        refuse_random(
          "properties: (temporal formulas)",
          "how TLC's simulation mode checks a temporal formula on a run that is cut at its depth has not been established for GLA+; check them with search: :exhaustive"
        )

    if s.refines != [],
      do:
        refuse_random(
          "refines:",
          "a refinement is a temporal formula, and how TLC's simulation mode checks one on a run that is cut at its depth has not been established for GLA+; check it with search: :exhaustive"
        )

    if s.eventually != [],
      do:
        refuse_random(
          "eventually:",
          "that something happens in every run is a statement about whole runs, and a random run is cut at its depth; check it with search: :exhaustive"
        )

    if s.leads_to != [],
      do:
        refuse_random(
          "leads_to:",
          "that something is followed by something in every run is a statement about whole runs, and a random run is cut at its depth; check it with search: :exhaustive"
        )

    %{s | search: {:random, Keyword.take(opts, [:runs, :depth, :seed])}}
  end

  def check_search!(%__MODULE__{search: other}) do
    raise ArgumentError,
          "search: is :exhaustive or {:random, runs: N, depth: D, seed: S}, got #{inspect(other)}"
  end

  @doc "Whether the scenario is searched at random (`search: {:random, ...}`)."
  @spec random?(t()) :: boolean()
  def random?(%__MODULE__{search: search}), do: match?({:random, _}, search)

  # The processes of a node that starts again are clients that are not
  # there at the start, on that node.
  defp with_restarts(%__MODULE__{restart: []} = s), do: s

  defp with_restarts(%__MODULE__{} = s) do
    ok? =
      Keyword.keyword?(s.nodes) and is_list(s.restart) and
        Enum.all?(s.restart, fn
          {node, procs} ->
            Keyword.has_key?(s.nodes, node) and Keyword.keyword?(procs) and procs != [] and
              Enum.all?(
                procs,
                &match?({_, {m, f, a}} when is_atom(m) and is_atom(f) and is_list(a), &1)
              )

          _ ->
            false
        end)

    unless ok? do
      raise ArgumentError,
            "restart: takes, for a node of nodes:, the processes it has when it starts again, as in [b: [bob2: {Mod, :fun, [arg]}]] (an entry for each start), got #{inspect(s.restart)}"
    end

    born = Enum.flat_map(s.restart, fn {_node, procs} -> procs end)

    # (nobody has the pid of a process before it is there: it is found by
    # a name, or it says who it is)
    for {name, spec} <- s.clients ++ s.servers ++ s.statems ++ born,
        {later, _} <- born,
        mentions?(spec, {:pid, later}) do
      raise ArgumentError,
            "#{inspect(name)} is given {:pid, #{inspect(later)}}: the pid of a process of a node that starts again is not known before it starts"
    end

    nodes =
      Enum.reduce(s.restart, s.nodes, fn {node, procs}, nodes ->
        Keyword.update!(nodes, node, &(&1 ++ Keyword.keys(procs)))
      end)

    %{s | clients: s.clients ++ born, nodes: nodes}
  end

  defp plain?(t) when is_function(t) or is_pid(t) or is_port(t) or is_reference(t), do: false
  defp plain?(t) when is_tuple(t), do: plain?(Tuple.to_list(t))
  defp plain?([h | t]), do: plain?(h) and plain?(t)
  defp plain?(%{} = map), do: plain?(Map.to_list(map))
  defp plain?(_), do: true

  defp mentions?(term, what) when term == what, do: true
  defp mentions?(term, what) when is_tuple(term), do: mentions?(Tuple.to_list(term), what)
  defp mentions?([h | t], what), do: mentions?(h, what) or mentions?(t, what)
  defp mentions?(%{} = map, what), do: mentions?(Map.to_list(map), what)
  defp mentions?(_, _), do: false
end
