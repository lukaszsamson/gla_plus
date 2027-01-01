defmodule GlaPlus.Replay.Nodes do
  @moduledoc """
  A counterexample of a scenario with `nodes:` as a script for real
  connected nodes (`GlaPlus.Replay.script/3` for such a scenario).

  The script starts a `:peer` node for each node of the scenario and takes
  the steps of the trace one after the other:

    * **A step of a process.** The scenario's own code runs, compiled
      with a stop before every call that another process can notice (a
      send, a call, a monitor, `Node.disconnect/1`, ...), before every
      `receive` and at the two ends of a callback. One process of all
      nodes runs at a time, from one stop to the next. Where it stops has
      to be what the step says: the same operation on the same line, with
      the same message, reply or state.
    * **A signal between two nodes arrives.** The connections between the
      nodes go through the script, which reads what a packet is (a
      message, a monitor, a `DOWN`, ...) and keeps it until the trace says
      that it arrives. The bytes are the node's own and their order on a
      connection is kept: when a packet is let through, what was sent
      before it over that connection is let through with it, ahead of the
      trace's step for it. `steps/2` gives no script where that would be
      seen. What is still kept when the connection ends is lost. A message
      to a process of an earlier start of a node is passed on, and the
      node drops it.
    * **A name server of `:global` takes a step.** The real servers run
      OTP's code. A debug function of `:sys` holds each of them in front
      of the messages that the trace has a step for: the end of a
      connection, the `DOWN` of a named process, a registration or a
      removal, a report of a lost connection, a request to disconnect,
      and the two messages of an exchange of names. At the step the
      script lets one message of that kind pass and waits until the server
      has handled it. The process that begins an exchange is suspended
      until the trace's step for that, and then until the step that
      releases the lock (a locker that tells a third node of the names
      deletes its lock directly after that). A nodedown that the trace has
      after another node's report is kept from the server by a process of
      the script that subscribes in its place. After every step of the trace the
      script compares what each server has (the nodes it lists, the names
      and their owners, the ends of connections it has still to handle)
      and the reports and kills on the connections with the model's
      state. A trace in which a server handles its mailbox in
      another order that the script cannot force, or a connection its
      packets in another order, gets no script, nor does
      one with a kind of step that the script does not know.
      In a scenario of two nodes whose trace has no global name the nodes
      run with `-connect_all false`: the script leaves out the steps of
      the name servers and says how many there were.
    * **A timer fires.** `:erlang.start_timer/3` starts a real one. After
      every step the script checks that a timer the trace has fire later
      is still running, and at the step of the trace it waits until the
      timer is over and its message, with its reference, is in the
      mailbox. The process is not suspended while it has a timer, since
      OTP 29 stops the timers of a suspended process. A timer with other
      steps before it fires or is cancelled gets a script only when at
      least 1000 ms of it are left at each of them.
    * **A lock server answers.** The caller runs OTP's lock code with
      stops around the probe and each request, and the real name servers
      decide. The script orders the requests of a server as the trace has
      them handled: the caller's request to the server of its own node is
      not sent until that step (the script keeps it in a table, and sends
      it for the caller), one to another node is on the connection until
      then. A request that is ahead of something else on its connection
      reaches the server with that, earlier than the trace's step; the
      requests for the same resource that the trace has handled before it
      are given to the server first. After giving a request to a server
      the script asks it for its state (`:sys.get_state/1`), to know that
      the request is handled. A reply is kept on the connection until its
      step, or is with the suspended caller earlier, when it was ahead of
      something else.
    * **A scope learns of a membership change.** The script keeps the
      packets of one scope for another until the trace's step, then lets
      them through one by one until the receiving scope has the
      membership of the model's state, and gives up after ten seconds. It
      asks the scope for its state before it reads the membership. So the
      step shows that the scope came to this membership, not that one
      update arrived. The script suspends a scope (a process of OTP) when
      an update has to arrive early, ahead of something else on the
      connection, and before a step that ends a connection: the scope is
      told of that at once, and handles it at the trace's step. The return
      value of each read of a client is compared.
    * **A node stops or starts again.** The script halts the peer or
      boots another under the same name with the next set of clients
      from `restart:`, registered as `registered:` says. Old pids still
      refer to the previous peer.
    * **Two nodes connect** when the trace says so; until then an attempt
      waits in its handshake.

  With `async_signals: :all` and no `nodes:` there is one node, which is
  `:nonode@nohost` to the model. The messages and signals inside it are on
  their way too, and `GlaPlus.Replay.Local` orders the steps by them.

  The script sends the program's processes no message of its own (one of
  the program that it has kept, it passes on). To a
  process of its own on each node it sends one behind each packet it lets
  through (to know that the node has taken the packet in), and to the name
  server and the scopes of `:pg` the requests for their state above.

  After each step the script compares what the nodes have with the
  model's state: the message that is taken, who is dead and why, which
  nodes are connected. The first difference ends it with `COULD NOT
  REPLAY` and the step.

  ## What a run shows

  The last line of the script is what the run has shown, and the lines
  before it say why:

    * `TRACE MATCHED` (a line on the way, never the last): every step of
      the trace was taken on the nodes and was what the trace says.
    * `OUTCOME MATCHED` (exit status 0): and the processes end as in the
      model's last state: results, reasons of exits, states of servers,
      and what the scenario's `replay:` expects. The property itself was
      not asked of the nodes.
    * `REPRODUCED` (0): and the property was asked of the nodes and is
      violated there.
    * `REPRODUCED WITH DELAYED MESSAGES` and `OUTCOME MATCHED WITH DELAYED
      MESSAGES` (0): the same, in a run in which the script kept messages back
      (`async_signals: :all`, `GlaPlus.Replay.Local`). Erlang guarantees
      the order of the signals of one process to another and no more, so such a
      delay is allowed. It is not shown that the BEAM does it: a current OTP
      may do so rarely or never on one node.
    * `NOT REPRODUCED` (1): every step was taken, and the end is another,
      or the property holds for what the nodes have.
    * `COULD NOT REPLAY` (3): a step was not what the trace says.

  Which of the two the script can come to is decided by the property the
  counterexample is of (`violated` of the result):

    * an Elixir function of the view (`invariants:`, `finally:`): it is
      called with a view of what the nodes have, and has to be false. The
      view's `finished`, `connected` and `links` are the model's, and so is
      that all has settled (`GlaPlus.Laws.membership_consistent/4`).
    * `Deadlock`: every process is let go at the end, and none may go on
      in the time of `wait:`.
    * `NoCrash`: a process of the nodes has ended with a reason that is
      a crash.
    * all others end with `OUTCOME MATCHED` at best: `checks:` by name
      (what they are about, mailboxes, monitors, timers, tables, is not
      compared at the end), invariants and properties of TLA+, a
      refinement, and `:one_outcome`, which is about two runs that end
      differently where the script makes one. Two references, functions
      or stack traces are the same to the comparison with the model's
      state: what depends on which reference it is, is not shown by it.

  The status is 0 for both because nothing the script has looked at
  differs from the counterexample; what it has not looked at is in the
  last line.

  ## What cannot be forced

  The model lets a signal arrive at any moment and knows no order between
  the signals of two senders. Real nodes have one connection with one
  order, and some signals no connection carries: a node tells its own
  processes of a connection that has ended (`nodedown`, `:noconnection`)
  at once. `steps/2` follows the trace with both in mind. A signal that
  real nodes would have delivered earlier is harmless while its receiver
  does not look; where it would be seen the trace is refused with
  `cannot replay this trace`, the step and the reason. That holds for
  messages, monitors, links and `DOWN`s, for the requests to a lock
  server (a server that is asked about the resource before the trace has
  it handle a request it really has; a lock of a holder whose connection
  has ended, which the real server gives up at once and the model at a
  later step) and for a scope of `:pg` that handles what it has in its
  mailbox when a process of its node joins or leaves.

  What the script cannot know before it runs ends it with `COULD NOT
  REPLAY`: a machine that is too slow for a timer; the order in which a real node does two things that the trace
  has in another order and the script has no hold on (a scope that
  handles two updates it has together, where the trace has a state
  between them; an update of `:pg` whose packet is not where the trace
  has it).
  """

  alias GlaPlus.Scenario
  alias GlaPlus.Replay.{Local, NameServers}
  alias GlaPlus.TLC.Value

  # How much of a real timer has to be left (ms) for the script to take
  # the steps that the trace has before the timer fires. (Measured with a
  # round trip between two nodes, ten steps, 24 scripts at once and a load
  # of 200 on 12 cores: 150 ms was too short for 27 of 40 runs, 300 ms for
  # one, 600 ms and 1000 ms for none.)
  @timer_floor 1000

  # node/0 of a node that has no name
  @nowhere :nonode@nohost

  @runtime Path.join([__DIR__, "..", "..", "..", "priv", "replay", "nodes.exs"])
  @external_resource @runtime
  @runtime_text File.read!(@runtime)

  # The calls a process of the script stops at, and the name the trace has
  # for each (the compiler's table, without what is left out below).
  @gates %{
    {:erlang, :start_timer, 3} => "start_timer",
    {:erlang, :cancel_timer, 1} => "cancel_timer",
    {:global, :register_name, 2} => "gn_register",
    {:global, :register_name, 3} => "gn_register",
    {:global, :re_register_name, 2} => "gn_replace",
    {:global, :re_register_name, 3} => "gn_replace",
    {:global, :unregister_name, 1} => "gn_remove",
    {:global, :whereis_name, 1} => "gn_lookup",
    {:global, :registered_names, 0} => "gn_names",
    {:global, :sync, 0} => "gn_sync",
    {:pg, :start_link, 0} => "pg_new",
    {:pg, :start_link, 1} => "pg_new",
    {:pg, :join, 2} => "pg_join",
    {:pg, :join, 3} => "pg_join",
    {:pg, :leave, 2} => "pg_leave",
    {:pg, :leave, 3} => "pg_leave",
    {:pg, :get_members, 1} => "pg_members",
    {:pg, :get_members, 2} => "pg_members",
    {:pg, :get_local_members, 1} => "pg_local",
    {:pg, :get_local_members, 2} => "pg_local",
    {:pg, :which_groups, 0} => "pg_groups",
    {:pg, :which_groups, 1} => "pg_groups",
    {:erlang, :nodes, 0} => "nodes",
    {Node, :list, 0} => "nodes",
    {:erlang, :nodes, 1} => "nodes",
    {Node, :list, 1} => "nodes",
    {:erlang, :disconnect_node, 1} => "disconnect",
    {Node, :disconnect, 1} => "disconnect",
    {:net_kernel, :monitor_nodes, 1} => "node_monitor",
    {:net_kernel, :monitor_nodes, 2} => "node_monitor",
    {Node, :connect, 1} => "connect",
    {:net_kernel, :connect_node, 1} => "connect",
    {:erlang, :monitor_node, 2} => "monitor_node",
    {Node, :monitor, 2} => "monitor_node",
    {:erlang, :process_flag, 2} => "flag",
    {Process, :flag, 2} => "flag",
    {:erlang, :link, 1} => "link",
    {Process, :link, 1} => "link",
    {:erlang, :unlink, 1} => "unlink",
    {Process, :unlink, 1} => "unlink",
    {:erlang, :monitor, 2} => "monitor",
    {:erlang, :monitor, 3} => "monitor",
    {Process, :monitor, 1} => "monitor",
    {Process, :monitor, 2} => "monitor",
    {:erlang, :demonitor, 1} => "demonitor",
    {:erlang, :demonitor, 2} => "demonitor",
    {Process, :demonitor, 1} => "demonitor",
    {Process, :demonitor, 2} => "demonitor",
    {:erlang, :alias, 0} => "alias",
    {:erlang, :alias, 1} => "alias",
    {Process, :alias, 0} => "alias",
    {Process, :alias, 1} => "alias",
    {:erlang, :unalias, 1} => "unalias",
    {Process, :unalias, 1} => "unalias",
    {:erlang, :make_ref, 0} => "make_ref",
    {:erlang, :unique_integer, 0} => "unique_int",
    {:erlang, :unique_integer, 1} => "unique_int",
    {:persistent_term, :put, 2} => "pt_put",
    {:persistent_term, :get, 1} => "pt_get",
    {:persistent_term, :get, 2} => "pt_get",
    {:persistent_term, :erase, 1} => "pt_erase",
    {:erlang, :is_process_alive, 1} => "alive",
    {Process, :alive?, 1} => "alive",
    {:erlang, :exit, 2} => "exit",
    {:erlang, :exit_signal, 2} => "exit",
    {Process, :exit, 2} => "exit",
    {:erlang, :register, 2} => "register",
    {Process, :register, 2} => "register",
    {:erlang, :unregister, 1} => "unregister",
    {:erlang, :whereis, 1} => "whereis_a",
    {Process, :whereis, 1} => "whereis_a",
    {GenServer, :whereis, 1} => "whereis_g",
    {Process, :unregister, 1} => "unregister",
    {:erlang, :spawn, 1} => "spawn",
    {:erlang, :spawn_link, 1} => "spawn",
    {:erlang, :spawn_monitor, 1} => "spawn",
    {:erlang, :send, 2} => "send",
    {:erlang, :send, 3} => "send",
    {Process, :send, 3} => "send",
    {GenServer, :cast, 2} => "cast",
    {:gen_server, :cast, 2} => "cast",
    {GenServer, :reply, 2} => "reply",
    {:gen_server, :reply, 2} => "reply",
    {GenServer, :call, 2} => "call",
    {GenServer, :call, 3} => "call",
    {:gen_server, :call, 2} => "call",
    {:gen_server, :call, 3} => "call",
    {GenServer, :stop, 1} => "stop",
    {GenServer, :stop, 2} => "stop",
    {GenServer, :stop, 3} => "stop",
    {Supervisor, :stop, 1} => "stop",
    {Supervisor, :stop, 2} => "stop",
    {Supervisor, :stop, 3} => "stop",
    {:gen_server, :stop, 1} => "stop",
    {:gen_server, :stop, 3} => "stop",
    {:gen_statem, :call, 2} => "call",
    {:gen_statem, :call, 3} => "call",
    {:gen_statem, :cast, 2} => "cast",
    {:gen_statem, :reply, 2} => "reply",
    {:gen_statem, :start, 3} => "start",
    {:gen_statem, :start, 4} => "start",
    {:gen_statem, :start_link, 3} => "start",
    {:gen_statem, :start_link, 4} => "start",
    {:gen_statem, :stop, 1} => "stop",
    {:gen_statem, :stop, 3} => "stop",
    {:sys, :terminate, 2} => "stop",
    {:sys, :terminate, 3} => "stop",
    {GenServer, :start, 2} => "start",
    {GenServer, :start, 3} => "start",
    {GenServer, :start_link, 2} => "start",
    {GenServer, :start_link, 3} => "start",
    {GlaPlus.Node, :stop, 1} => "node_stop",
    {GlaPlus.Node, :start, 1} => "node_start",
    {GlaPlus.Model, :choose, 1} => "choose"
  }

  @doc """
  The script for `result`, a counterexample of `scenario` with its trace.
  Raises `ArgumentError` with the reason when there can be none.
  """
  @spec script(GlaPlus.Check.t(), Scenario.t(), keyword(), [Path.t()]) :: String.t()
  def script(result, scenario, expect, paths) do
    if result.kind != :counterexample or result.trace in [nil, []] do
      raise ArgumentError,
            "replay is for a counterexample with a trace; this result is #{inspect(result.kind)}"
    end

    if result.states == nil,
      do: raise(ArgumentError, "cannot replay this trace: the result has no states")

    local? = scenario.async_signals == :all
    scenario = if local?, do: one_node(scenario), else: scenario
    refuse_scenario(scenario)
    states = all = :erlang.binary_to_term(result.states)
    names? = names?(states)
    shared? = scenario.connect_all or (length(scenario.nodes) == 2 and names?)
    states = Enum.zip(tl(states), tl(texts(result.trace, states)))

    if local? and names?,
      do: cannot(1, "a global name with async_signals: :all is not replayed")

    {steps, signals} = steps(states, hd(all), scenario, shared?)

    claim =
      case claim(result) do
        {:law, _} = law ->
          # The view gives even a client of a future boot a model pid.
          # There is no such pid on the nodes to ask the law about.
          last = List.last(all).vars

          if Enum.any?(scenario.clients, fn {name, _} -> not born?(last, name) end),
            do: not_asked(result.property, "a client of a later start has no pid yet"),
            else: law

        other ->
          other
      end

    {steps, pending} =
      if local? do
        last = List.last(all).vars

        Local.schedule(steps, signals, %{
          alive: &alive?(last, &1),
          trap: &trap?(last, &1),
          law: match?({:law, _}, claim)
        })
      else
        {steps, []}
      end

    steps = timers(steps)

    config =
      config(result, scenario, all, steps, expect, paths, claim, {names?, shared?})
      |> Map.put(:pending, pending)

    """
    # GENERATED by GlaPlus.Replay from the counterexample of scenario
    # #{inspect(scenario.name)} (#{result.property}), for #{length(scenario.nodes)} connected nodes.
    # GLA replay limit #{config.limit} ms
    #
    # Run from the directory the scenario's files are relative to:
    #   elixir THIS_FILE
    #
    # The script starts the nodes itself (with a name and a cookie of their
    # own, and without epmd) and stops them. Each step of the trace is
    # taken on them: a process runs from one call that others can notice to
    # the next, and what a node sends to another is kept here until the
    # trace says that it arrives. The script sends the scenario's processes
    # nothing of its own. (To a process of its own on each node, and to
    # the name server and the pg scopes of OTP, it does: see
    # GlaPlus.Replay.Nodes.) The first difference from the trace ends the
    # script with COULD NOT REPLAY and the step.
    #
    # The last line says what the run has shown:
    #   REPRODUCED       the steps of the trace, the model's end, and the
    #                    property itself, asked of the nodes (status 0)
    #   OUTCOME MATCHED  the steps and the end; the property is one that
    #                    this script does not ask of the nodes (status 0)
    #   ... WITH DELAYED MESSAGES
    #                    one of these two, in a run in which the script kept
    #                    messages back. The order of signals that Erlang
    #                    guarantees allows that; a current OTP may never do
    #                    it on one node (status 0)
    #   NOT REPRODUCED   the steps, and another end (status 1)
    #   COULD NOT REPLAY a step was not what the trace says (status 3)

    #{GlaPlus.Replay.killed()}
    for dir <- #{inspect(paths, limit: :infinity)}, File.dir?(dir), do: Code.append_path(dir)

    #{runtime()}
    id = Base.encode16(:crypto.strong_rand_bytes(5), case: :lower)

    steps = [
    #{Enum.map_join(steps, ",\n", &step_text/1)}
    ]

    # the laws of GLA+ that the scenario uses
    laws = [
    #{Enum.map_join(laws(claim, scenario), ",\n", &law_text/1)}
    ]

    config = #{inspect(config, limit: :infinity, pretty: true, width: 90, printable_limit: :infinity)}

    GlaReplay.Main.run(
      Map.merge(config, %{
        id: id,
        cookie: Base.encode16(:crypto.strong_rand_bytes(20)),
        steps: steps,
        runtime: runtime,
        laws: for({mod, code} <- laws, into: %{}, do: {mod, Base.decode64!(code, ignore: :whitespace)}),
        paths: Enum.uniq(Enum.map(Path.wildcard(Path.join(:code.lib_dir(:elixir), "../*/ebin")), &Path.expand/1) ++ config.paths)
      })
    )
    """
  end

  # The one node of a scenario without `nodes:`, by the name that node/0
  # has in the model.
  defp one_node(scenario) do
    all = Keyword.keys(scenario.servers ++ scenario.statems ++ scenario.clients)
    %{scenario | nodes: [{@nowhere, all}]}
  end

  # (a step's data on lines of its own, under what the trace says)
  defp step_text(step) do
    {text, step} = Map.pop(step, :text)

    "  # #{step.n} [#{step.proc}] #{String.replace(text, "\n", " ")}\n  " <>
      inspect(Map.put(step, :text, text),
        limit: :infinity,
        printable_limit: :infinity,
        width: :infinity
      )
  end

  # The modules of the part that is the same in every script; those that
  # go to the nodes are kept with their code.
  @doc false
  def runtime(replacements \\ %{}) do
    [head | rest] = String.split(@runtime_text, ~r/^defmodule /m)

    {modules, names} =
      Enum.map_reduce(rest, [], fn text, names ->
        [name] = Regex.run(~r/^[\w.]+/, text)
        bin = "bin_" <> (name |> String.split(".") |> List.last() |> String.downcase())

        definition = Map.get(replacements, name, "defmodule " <> text)

        if name in ["GlaReplay.Epmd", "GlaReplay.Gate", "GlaReplay.Agent", "GlaReplay.Locker"],
          do: {"{:module, _, #{bin}, _} =\n" <> definition, [{name, bin} | names]},
          else: {definition, names}
      end)

    head <>
      Enum.join(modules) <>
      "\nruntime = [" <>
      Enum.map_join(Enum.reverse(names), ", ", fn {name, bin} -> "{#{name}, #{bin}}" end) <> "]\n"
  end

  # ---------------------------------------------------------------------
  # What the script is told besides the steps

  defp config(result, scenario, states, steps, expect, paths, claim, {names?, shared?}) do
    first = hd(states).vars
    last = List.last(states).vars
    servers = Keyword.keys(scenario.servers ++ scenario.statems)
    all = servers ++ Keyword.keys(scenario.clients)
    started = started(last) -- started(first)

    ends =
      for(name <- all, do: {name, ended(name, last, name in servers)}) ++
        for name <- started, do: {name, ended(name, last, true)}

    {wait, expect} = Keyword.pop(expect, :wait, 300)

    %{
      supervisor: Enum.any?(result.trace, &supervisor?(&1.loc)),
      nodes: scenario.nodes,
      links: links(first),
      otp: to_string(:erlang.system_info(:otp_release)),
      auto_connect: scenario.auto_connect,
      shared: shared?,
      end_names: if(names?, do: global_names(last)),
      late: steps |> Enum.flat_map(&Map.get(&1, :overtakes, [])) |> Enum.uniq(),
      end_servers: if(shared?, do: end_servers(steps, last, scenario)),
      connect_all: scenario.connect_all,
      files: Enum.map(scenario.files, &Path.relative_to_cwd(Path.expand(&1))),
      modules: scenario.modules,
      paths: paths,
      gates: gates(scenario),
      stubs: scenario.stubs,
      servers:
        for({name, {mod, arg}} <- scenario.servers, do: {name, {GenServer, :start, [mod, arg]}}) ++
          for(
            {name, {mod, arg}} <- scenario.statems,
            do: {name, {:gen_statem, :start, [mod, arg, []]}}
          ),
      clients: scenario.clients,
      restart: scenario.restart,
      keep_alive: scenario.keep_alive,
      registered: scenario.registered,
      ends: ends,
      started: started,
      expect: expect,
      wait: wait,
      stuck: claim == :stuck,
      claim: claim,
      expect_exit: scenario.expect_exit,
      finished: match?(%{finished: true}, result.violated),
      connected:
        length(links(last)) == div(length(scenario.nodes) * (length(scenario.nodes) - 1), 2),
      end_links: links(last),
      limit: 120_000 + 2_000 * length(states)
    }
  end

  # The trace has a global name in it, or a request for one.
  defp names?(states) do
    Enum.any?(states, fn state ->
      match?({:rec, %{"out" => ["sys", "gn_" <> _, _]}}, state.vars["last"]) or
        Value.get(state.vars["sys"], "gn") != {:set, []}
    end)
  end

  defp gates(scenario) do
    if scenario.shared_ets, do: Map.put(@gates, {:ets, :_, :_}, "ets"), else: @gates
  end

  # The modules of GlaPlus.Laws, when the scenario names them. (The checker
  # is not there when the script runs.)
  @laws [GlaPlus.Laws.Error, GlaPlus.Laws.Distributed, GlaPlus.Laws]

  defp laws(claim, scenario) do
    asked =
      case claim do
        {:law, {mod, _, _}} -> [mod]
        _ -> []
      end

    used = asked ++ scenario.modules ++ for {_, {mod, _, _}} <- scenario.clients, do: mod

    if Enum.any?(used, &(&1 in @laws)) or
         Enum.any?(scenario.files, &String.contains?(File.read!(&1), "GlaPlus.Laws")),
       do: @laws,
       else: []
  end

  defp law_text(mod) do
    {^mod, beam, _} = :code.get_object_code(mod)
    code = beam |> Base.encode64() |> String.replace(~r/.{100}/, "\\0\n")
    "  {#{inspect(mod)}, \"\"\"\n#{code}\n\"\"\"}"
  end

  # What the script asks of the nodes about the property itself, by the
  # property the counterexample is of (`violated` of the result: its name
  # is that of every entry of the same function).
  #
  #   {:law, {m, f, args}}  an Elixir function of the view: it is called
  #   :stuck                Deadlock: nobody goes on when all are let go
  #   :crash                NoCrash: a process has ended with a crash
  #   {:not_asked, why}     nothing: the end of the run is all there is
  defp claim(%{violated: violated, property: property}) do
    case violated do
      %{kind: kind, finished: nil} when kind in [:always, :finally] ->
        not_asked(
          property,
          "the model has not said whether the run has ended in its last state, which the function may ask for"
        )

      %{module: GlaPlus.Laws.Distributed, function: :no_orphan_workers} ->
        not_asked(
          property,
          "it looks at the states, names and tables of processes started during the run, which are not read there"
        )

      %{module: GlaPlus.Laws.Distributed, function: :covers_membership} ->
        not_asked(
          property,
          "it is false also where not all has settled, and only the model says so"
        )

      %{kind: kind, module: m, function: f, args: args} when kind in [:always, :finally] ->
        {:law, {m, f, args}}

      %{kind: :deadlock} ->
        :stuck

      %{kind: :invariant, name: "NoCrash"} ->
        :crash

      %{kind: :one_outcome} ->
        not_asked(
          "one_outcome",
          "it needs two runs that end differently, and this is one of them (the other is not run)"
        )

      %{kind: :check, name: name} ->
        not_asked(
          name,
          "what the check is about is not compared at the end (mailboxes, monitors, timers, locks, tables, supervisors)"
        )

      %{kind: :invariant, name: name} ->
        not_asked(name, "it is written in TLA+, about the state of the model")

      %{kind: :property} ->
        not_asked(
          property,
          "it is written in TLA+, about the states of the model one after the other"
        )

      nil ->
        not_asked(
          property || "the property",
          "the result does not say which of the scenario's properties it is (`violated`)"
        )
    end
  end

  defp not_asked(name, why), do: {:not_asked, "#{name} was not asked of the nodes: #{why}"}

  defp ended(name, vars, server?) do
    cond do
      not born?(vars, name) ->
        :not_started

      not server? and Value.get(Value.get(vars["frame"], {:mv, to_string(name)}), "pc") == "done" ->
        {:ok, result(vars, name)}

      reason = dead(vars, name) ->
        {:exit, elem(reason, 0)}

      true ->
        alive(name, vars)
    end
  end

  defp alive(name, vars) do
    case term(Value.get(vars["st"], {:mv, to_string(name)})) do
      :"$none" -> {:alive, :waiting}
      state -> {:alive, {:state, state}}
    end
  end

  # ---------------------------------------------------------------------
  # What is not replayed, whatever the trace

  # Match the calls as compiled, including System functions inlined
  # as calls of :erlang. Replacing a timer does not replay a real tick.
  defp clock_or_timer?({m, f, a}) do
    cond do
      m in [System, :erlang] and f in [:system_time, :monotonic_time, :time_offset] -> a in [0, 1]
      m in [Process, :erlang] and f == :send_after -> a in [3, 4]
      m == :erlang and f == :start_timer -> a in [3, 4]
      m in [Process, :erlang] and f in [:cancel_timer, :read_timer] -> a in [1, 2]
      m == Process and f == :sleep -> a == 1
      true -> false
    end
  end

  defp refuse_scenario(s) do
    reason =
      cond do
        Enum.any?(Map.keys(s.stubs), &(not clock_or_timer?(&1))) ->
          "only clock and timer stubs are replayed on several nodes"

        stub = Enum.find(s.stubs, &(not stub_there?(&1, s))) ->
          {{_, _, arity}, {mod, fun}} = stub

          "the stub #{inspect(mod)}.#{fun}/#{arity} must be exported by a module of the scenario's files: or modules: (the script puts its stops into those modules, and runs the stub on the nodes from there)"

        Enum.any?(Keyword.keys(s.statems), fn p -> not Enum.any?(s.nodes, &(p in elem(&1, 1))) end) ->
          "a gen_statem must be assigned to a node"

        s.registry == :source ->
          "a Registry is not replayed on several nodes"

        true ->
          nil
      end

    if reason, do: raise(ArgumentError, "cannot replay this scenario: #{reason}")
  end

  # (as GlaReplay.Main.instrumented/1 finds the module when the script
  # runs: among those of the files, or named)
  defp stub_there?({{_, _, arity}, {mod, fun}}, s) do
    in_files = for {m, _} <- GlaPlus.Loader.compile_files(s.files), do: m

    (mod in in_files or mod in s.modules) and Code.ensure_loaded?(mod) and
      function_exported?(mod, fun, arity)
  end

  @doc false
  @spec cannot(integer(), String.t()) :: no_return()
  def cannot(n, text), do: raise(ArgumentError, "cannot replay this trace: step #{n}: #{text}")

  # ---------------------------------------------------------------------
  # The steps

  # (TLC numbers states, the trace is of the steps between them; a step
  # without a line, if any, has no text)
  defp texts(trace, states) do
    by_n = Map.new(trace, &{&1.n, &1})
    for state <- states, do: by_n[state.n] || %{text: "", loc: nil}
  end

  defp supervisor?("supervisor.erl:" <> _), do: true
  defp supervisor?(_), do: false

  # The real stop sends its monitors and request together. Find the
  # corresponding lookup in the caller, even with other turns between.
  defp requests(states) do
    {_, requests} =
      Enum.reduce(states, {%{}, %{}}, fn {state, line}, {starts, requests} ->
        {:rec, last} = state.vars["last"]
        p = last["p"]

        case {line.loc, last["out"]} do
          {"lib/gla_plus/prelude.ex:" <> _, ["sys", "whereis_g", [to]]} ->
            {Map.put(starts, p, {state.n - 1, to}), requests}

          {"lib/gla_plus/prelude.ex:" <> _, ["sys", "monitor", [_, to, _]]} ->
            case starts[p] do
              {n, ^to} -> {Map.put(starts, p, {:remote, n, to}), requests}
              _ -> {starts, requests}
            end

          {_, ["sys", "stopreq", [to, reason, _]]} ->
            case starts[p] do
              {:remote, n, ^to} ->
                {Map.delete(starts, p), Map.put(requests, n, [term(to), term(reason)])}

              _ ->
                cannot(state.n - 1, no_stop(line.text, state.vars, last["p"], to))
            end

          _ ->
            {starts, requests}
        end
      end)

    requests
  end

  # (the script follows the stop of a process of another node: the two
  # monitors, the request and the answer on the connection. One inside a
  # node is done by a helper process of OTP that the model does not have.)
  defp no_stop(text, vars, p, to) do
    far? =
      case term(to) do
        {:"$pid", name} -> place(vars, {:mv, to_string(name)}) != place(vars, p)
        {name, node} when is_atom(name) and is_atom(node) -> node != place(vars, p)
        _ -> false
      end

    if far? do
      "#{text}: this stop request is not replayed: the script did not find the caller's lookup and monitor of the process that belong to it"
    else
      "#{text}: a stop of a process of the caller's own node (GenServer.stop, Supervisor.stop, :sys.terminate) is not replayed on several nodes; only the stop of a process of another node is"
    end
  end

  defp end_servers([], last, scenario),
    do: NameServers.view(last, Keyword.keys(scenario.nodes))

  defp end_servers(steps, _last, _scenario), do: List.last(steps).gn

  defp steps(states, first, scenario, shared?) do
    files = sources(scenario)

    exchanges =
      if shared? do
        befores = [first.vars | for({state, _} <- states, do: state.vars)]

        states
        |> Enum.zip(befores)
        |> Enum.map(fn {{state, _}, before} -> {state.n - 1, before, state.vars} end)
        |> NameServers.exchanges()
      else
        %{}
      end

    gn = NameServers.new(Keyword.keys(scenario.nodes), scenario.connect_all, shared?, exchanges)

    w = %{wires(first.vars) | local: scenario.async_signals == :all}

    {steps, {_, w}} =
      Enum.map_reduce(
        states,
        {first.vars, %{w | deaths: deaths(states, first), requests: requests(states), gn: gn}},
        fn {state, line}, {before, w} ->
          {step, w} = step(state.n - 1, before, state.vars, line, w, scenario, files)
          {step, {state.vars, w}}
        end
      )

    NameServers.together!(w.gn.late, steps, links(first.vars))

    steps =
      steps
      |> flying(w.all)
      |> lock_requests(links(first.vars))
      |> lock_replies()
      |> NameServers.at_once()
      |> deliveries()

    {steps, Map.values(w.all)}
  end

  # ---- lock requests on a connection
  #
  # A lock server takes its requests in the order in which they come to
  # it, and at once. The model lets each wait as long as it likes. The
  # script makes the order the trace's: a request of a process of the
  # server's own node is kept back until the step in which the server
  # handles it, one of another node is on the connection until then.
  #
  # But a connection has one order. When the trace lets something arrive
  # that was sent behind a request, the request arrives with it, and the
  # server handles it then, before the trace's step. Nobody can tell while
  # nothing asks that server for the same resource in between; the
  # requests for it that the trace has handled first are given to the
  # server first (`release`: those kept back). Where real nodes cannot
  # take the trace's order, or the difference would be seen, there is no
  # script.
  defp lock_requests(steps, links) do
    reqs = requests_of(steps, links)

    {steps, _} =
      Enum.map_reduce(steps, {reqs, links}, fn step, {reqs, links} ->
        {step, reqs} =
          case step do
            %{do: :local_lock, proc: p, site: site} ->
              i =
                Enum.find_index(
                  reqs,
                  &(&1.caller == p and &1.site == site and &1.decide == step.n)
                )

              case i && Enum.at(reqs, i) do
                # (given to the server at an earlier step)
                %{real: real} when real != nil ->
                  {Map.put(%{step | do: :nothing}, :given, real), reqs}

                nil ->
                  {step, reqs}

                _ ->
                  {step, List.update_at(reqs, i, &%{&1 | real: step.n})}
              end

            %{do: :arrive} ->
              ahead(step, reqs, steps)

            _ ->
              {step, reqs}
          end

        links = step.links || links
        # (what is on a connection that ends is lost, and the model has
        # no step for it)
        reqs =
          Enum.reject(
            reqs,
            &(&1.real == nil and &1.far and &1.sent <= step.n and
                Enum.sort([&1.home, &1.site]) not in links)
          )

        {step, {reqs, links}}
      end)

    steps
  end

  # Every request of the trace: who asks which server for what, the step
  # in which it is made and the one in which the server handles it.
  defp requests_of(steps, links) do
    {reqs, _} =
      Enum.reduce(steps, {[], links}, fn step, {reqs, links} ->
        after_step = step.links || links

        reqs =
          case step do
            %{do: :turn, op: "gl_contact", value: [site, _action, {res, _}], home: home} ->
              far = home != site

              if far and Enum.sort([home, site]) not in after_step do
                reqs
              else
                # (before the caller has its answers: a later request of
                # it to this server is another one)
                decide =
                  steps
                  |> Enum.find(fn later ->
                    later.n > step.n and later.proc == step.proc and
                      (match?(%{do: :local_lock, site: ^site}, later) or
                         match?(%{do: :arrive, lock: "gl_decide", over: {^home, ^site}}, later) or
                         match?(%{do: :turn, op: "gl_reply"}, later))
                  end)
                  |> then(&if(match?(%{do: :turn}, &1), do: nil, else: &1))

                req = %{
                  caller: step.proc,
                  home: home,
                  site: site,
                  res: res,
                  far: far,
                  sent: step.n,
                  decide: decide && decide.n,
                  real: nil
                }

                reqs ++ [req]
              end

            _ ->
              reqs
          end

        {reqs, after_step}
      end)

    reqs
  end

  # Something arrives over the connection from `a` to `b`. The requests
  # for the lock server of `b` that were sent before it arrive first.
  defp ahead(%{over: {a, b}} = step, reqs, steps) do
    n = step.n

    wanted =
      if step[:lock] == "gl_decide",
        do: Enum.find(reqs, &(&1.caller == step.proc and &1.site == b and &1.decide == n))

    sent =
      cond do
        wanted -> wanted.sent
        # (a reply is sent when the server has the request)
        step[:lock] == "gl_arrive" -> answered(reqs, step.proc, a, n)
        true -> Map.get(step, :sent, n)
      end

    first =
      for r <- reqs,
          r.far,
          r.home == a,
          r.site == b,
          r.real == nil,
          r.sent < sent,
          r != wanted,
          do: r

    {step, reqs} =
      Enum.reduce(Enum.sort_by(first, & &1.sent), {step, reqs}, fn r, {step, reqs} ->
        r = Enum.find(reqs, &(&1.caller == r.caller and &1.site == r.site and &1.sent == r.sent))
        if r.real == nil, do: early_request(step, r, wanted, reqs, steps), else: {step, reqs}
      end)

    cond do
      wanted == nil ->
        {step, reqs}

      wanted.real != nil ->
        {Map.put(step, :given, wanted.real), reqs}

      true ->
        {Map.update(step, :decided, [{{b, a}, step.proc}], &(&1 ++ [{{b, a}, step.proc}])),
         real(reqs, wanted, n)}
    end
  end

  # the step in which the server of `site` really had the request of
  # `caller` whose reply arrives at step n
  defp answered(reqs, caller, site, n) do
    reqs
    |> Enum.filter(
      &(&1.caller == caller and &1.site == site and &1.decide != nil and &1.decide < n)
    )
    |> Enum.max_by(& &1.decide, fn -> %{real: n} end)
    |> Map.get(:real) || n
  end

  defp real(reqs, r, n) do
    Enum.map(reqs, fn x ->
      if x.caller == r.caller and x.site == r.site and x.sent == r.sent,
        do: %{x | real: n},
        else: x
    end)
  end

  # The request `r` reaches its server in this step, before the trace has
  # the server handle it.
  defp early_request(step, r, wanted, reqs, steps) do
    n = step.n
    who = "the lock request of #{r.caller} for #{inspect(r.res)}"

    before =
      "it was sent to #{r.site} at step #{r.sent}, before what arrives here over the same connection"

    if r.decide == nil do
      cannot(
        n,
        "on real nodes #{who} has reached the lock server of #{r.site} by now (#{before}), and the trace never has that server handle it"
      )
    end

    # those for the same resource that the trace has handled before it
    {step, reqs} =
      reqs
      |> Enum.filter(
        &(&1.site == r.site and &1.res == r.res and &1.real == nil and &1.decide != nil and
            &1.decide < r.decide)
      )
      |> Enum.sort_by(& &1.decide)
      |> Enum.reduce({step, reqs}, fn q, {step, reqs} ->
        order =
          "on real nodes the lock server of #{r.site} has #{who} from this step on (#{before}), and the trace has it handle the request of #{q.caller} for the same resource first (step #{q.decide})"

        cond do
          q == wanted or (q.far and q.home == r.home) ->
            cannot(n, order <> ", which is behind it on that connection")

          q.sent > n ->
            cannot(n, order <> ", which is made only at step #{q.sent}")

          q.far ->
            cannot(
              n,
              order <>
                ". That request is on the connection from #{q.home}: the script does not let a request of a third node arrive ahead of the trace"
            )

          true ->
            seen(q, n, steps, "#{q.caller}'s own request for #{inspect(q.res)}")
            {Map.update(step, :release, [q.caller], &(&1 ++ [q.caller])), real(reqs, q, n)}
        end
      end)

    seen(r, n, steps, who)

    step =
      step
      |> Map.update!(:early, &(&1 ++ [{:mail, r.caller, {:name, :global_name_server}}]))
      |> Map.update(
        :decided,
        [{{r.site, r.home}, r.caller}],
        &(&1 ++ [{{r.site, r.home}, r.caller}])
      )

    {step, real(reqs, r, n)}
  end

  # The server has the request `r` from step n on, and the trace has it
  # handled at a later step: nobody may ask that server about the
  # resource in between.
  defp seen(r, n, steps, who) do
    for %{do: :turn, op: op, home: home, value: [{res, _} | _]} = step <- steps,
        step.n > n and step.n < r.decide,
        op in ["gl_available", "gl_set", "gl_del"],
        home == r.site and res == r.res do
      cannot(
        step.n,
        "#{step.proc} asks the lock server of #{r.site} about #{inspect(res)}, and on real nodes that server has handled #{who} since step #{n}, where it arrived ahead of something sent behind it over the same connection; the trace has it handled only at step #{r.decide}"
      )
    end
  end

  # A reply ahead of another packet may reach the suspended caller early
  # only if this very decision has an arrival. A reply lost on disconnect
  # must stay on the wire. Match each arrival to its decision backwards
  # (`decided`: the step in which the server really has the request).
  defp lock_replies(steps) do
    {steps, _} =
      Enum.reduce(Enum.reverse(steps), {[], []}, fn step, {acc, replies} ->
        {step, replies} =
          case step do
            %{do: :arrive, over: pair, proc: p} ->
              early = for {^pair, caller} <- replies, do: {:lock_reply, :any, caller}
              step = %{step | early: early ++ step.early}
              {step, if(step[:lock] == "gl_arrive", do: [{pair, p} | replies], else: replies)}

            _ ->
              {step, replies}
          end

        {[step | acc], replies -- Map.get(step, :decided, [])}
      end)

    steps
  end

  # What a process that ends tells another node is on the connection when
  # it has ended; the model has it on its way a step or more later. So:
  # for each step, the signals of those that end in it.
  defp deaths(states, first) do
    {steps, _} =
      Enum.map_reduce(states, first.vars, fn {state, _}, before ->
        {added, _} = moved(before, state.vars)
        {{state.n - 1, added, died(before, state.vars), state.vars}, state.vars}
      end)

    for {n, _, died, _} <- steps, {p, _} <- died, reduce: %{} do
      acc ->
        keys =
          for {later, added, _, vars} <- steps,
              later >= n,
              {to, _, from, kind, nil} = key <- added,
              kind in ["down", "farexit"] and name(from) == p,
              place(vars, from) != place(vars, to),
              do: key

        Map.update(acc, n, keys ++ unsent(p, n, states, first), &(&1 ++ keys))
    end
  end

  # ... and those that the model never sends, since the connection ends
  # before: they are lost with it.
  defp unsent(p, n, states, first) do
    states
    |> Enum.map_reduce(first.vars, fn {state, _}, before ->
      {{state.n - 1, before, links(before) -- links(state.vars)}, state.vars}
    end)
    |> elem(0)
    |> Enum.find_value([], fn {later, before, cut} ->
      {:set, mons} = Value.get(before["sys"], "mons")
      {:set, halves} = Value.get(before["sys"], "flk")

      told =
        for({:rec, %{"of" => {:mv, _} = of, "by" => by}} <- mons, do: {of, by, "down"}) ++
          for [q, of] <- halves, do: {of, q, "farexit"}

      keys =
        for {of, by, kind} <- told,
            name(of) == p,
            Enum.sort([place(before, of), place(before, by)]) in cut,
            uniq: true,
            do: {by, :unsent, of, kind, nil}

      if later > n and keys != [], do: keys
    end)
  end

  defp timeouts(messages), do: Enum.count(messages, &match?({:timeout, :"$ref", _}, message(&1)))

  # The nodes have their own clocks: from the step that starts a timer
  # on, the real one runs. Where the trace has nothing between that step
  # and the one in which it fires, any time will do. Else the script has
  # to have taken the steps between them before the timer fires, and all
  # of them leave at least @timer_floor ms of it. (Real time passes in a
  # step that waits for a timer, or for a receive to give up. A timer
  # that is cancelled must not have fired by then.)
  defp timers(steps) do
    {open, _} =
      Enum.reduce(steps, {%{}, 0}, fn step, {open, now} ->
        now =
          case step do
            %{do: :timer, timer: id} when is_map_key(open, id) -> max(now, open[id].at)
            _ -> now + Map.get(step, :after, 0)
          end

        fires = if step.do == :timer, do: step.timer

        open =
          Map.new(open, fn {id, t} ->
            if step.do == :tick or id == fires,
              do: {id, t},
              else: {id, %{t | steps: [{step.n, t.at - now} | t.steps]}}
          end)

        over =
          case step do
            %{do: :timer, timer: id} -> [id]
            %{op: "cancel_timer", timer: id} -> [id]
            _ -> []
          end

        ended = for {p, _} <- step.died, {id, %{proc: ^p}} <- open, do: id
        for id <- over ++ ended, t = open[id], do: room(id, t)
        open = Map.drop(open, over ++ ended)

        case step do
          %{op: "start_timer", timer: id, value: [ms | _], proc: p} ->
            {Map.put(open, id, %{proc: p, ms: ms, at: now + ms, steps: []}), now}

          _ ->
            {open, now}
        end
      end)

    for {id, t} <- open, do: room(id, t)
    steps
  end

  defp room(n, %{ms: ms, steps: steps}) do
    case Enum.min_by(steps, &elem(&1, 1), fn -> nil end) do
      {at, left} when left < @timer_floor ->
        count = if length(steps) == 1, do: "1 step", else: "#{length(steps)} steps"

        cannot(
          n,
          "a timer of #{ms} ms with #{count} before it fires is not replayed" <>
            if(ms < @timer_floor,
              do: "",
              else: " (at step #{at} only #{max(left, 0)} ms of it are left)"
            ) <>
            ": the real timer may fire first; use a delay of at least #{@timer_floor + ms - left} ms or a stub"
        )

      _ ->
        :ok
    end
  end

  # What is on its way between the nodes after each step, as the script
  # tells packets apart. A signal that a death sends is an entry of the
  # model one step after the death: those of later steps are named too.
  # A real remote stop also sends both monitors at the lookup. Hold
  # them even if the model has yet to take the monitor steps.
  # Visit each signal at its two boundaries. Keep the active signals
  # in send order, including when a later monitor is backdated.
  @doc false
  def flying(steps, all) do
    events =
      for {id, e} <- all, e.wire, reduce: [] do
        events ->
          start = if e.kind in [:down, :farexit], do: 0, else: e.born
          stop = if e.how == :lost, do: e.gone + 1, else: e.gone

          cond do
            stop == :infinity -> [{start, id, want(e)} | events]
            start < stop -> [{start, id, want(e)}, {stop, id, nil} | events]
            true -> events
          end
      end

    {steps, _} =
      Enum.map_reduce(steps, {Enum.sort(events), :gb_trees.empty(), []}, fn step, state ->
        {_, _, now} = state = in_flight(state, step.n)
        {%{step | flying: now}, state}
      end)

    steps
  end

  defp in_flight({[{at, _, _} | _] = events, active, _}, n) when at <= n do
    {changes, rest} = Enum.split_while(events, &(elem(&1, 0) <= n))

    active =
      Enum.reduce(changes, active, fn
        {_, id, nil}, active -> :gb_trees.delete(id, active)
        {_, id, want}, active -> :gb_trees.insert(id, want, active)
      end)

    {rest, active, Enum.uniq(:gb_trees.values(active))}
  end

  defp in_flight(state, _n), do: state

  # boxes/5 dates a message by the step that delivers it on real nodes.
  # For an early packet this can be an earlier barrier, and for nodeup
  # it is the connection itself. Only require explicit delivery steps.
  defp deliveries(steps) do
    deliveries =
      for step <- steps,
          step.do in [:timer, :connect] or (step.do == :arrive and Map.has_key?(step, :sent)),
          into: %{},
          do: {step.n, step.do}

    for step <- steps do
      {since, step} = Map.pop(step, :since)

      case deliveries[since] do
        nil -> step
        kind -> Map.put(step, :delivery, {kind, since})
      end
    end
  end

  # (w: the signals on their way as `on`, oldest first; everything there
  # has been as `all`, by id; `lost`, those lost with this step's cut;
  # `void`, those abandoned on each connection; `last_arrived`, the
  # highest id delivered on it; `early`, for each process, those in its
  # real mailbox and not in the model's, with the reasons in `why`; `kills`,
  # those of them that have ended it; `boxes`, for each message of a
  # model's mailbox the step since which it is in the real one; `waits`,
  # the time of a receive that has begun; `deaths`, see there; `local`, the
  # signals inside a node are on their way too, and GlaPlus.Replay.Local
  # orders the steps by them)
  defp wires(vars) do
    if doomed(vars) != [],
      do: raise(ArgumentError, "cannot replay this trace: signals are on their way at the start")

    %{
      on: [],
      all: %{},
      void: %{},
      lost: [],
      last_arrived: %{},
      early: %{},
      why: %{},
      kills: [],
      boxes: %{},
      seq: 0,
      local: false,
      waits: %{},
      timers: %{},
      timed: %{},
      enumerating: %{},
      acked: %{},
      stopping: %{},
      requests: %{},
      deaths: %{},
      gn: nil,
      pg: %{queues: %{}, synced: %{}}
    }
  end

  @turns ~w(recv run receive resume started down fardown timeout event)

  defp step(n, before, vars, line, w, scenario, files) do
    {:rec, last} = vars["last"]
    act = last["act"]
    out = last["out"]
    p = name(last["p"])

    base = %{
      n: n,
      proc: p,
      text: line.text,
      do: :nothing,
      died: died(before, vars),
      links: if(links(before) != links(vars), do: links(vars)),
      flying: []
    }

    {added, gone} = moved(before, vars)
    arrival = arrived(act, out, p, gone, n)
    gone = gone -- List.wrap(arrival)
    cut = links(before) -- links(vars)

    if act == "gn_abort" or
         ((cut != [] or act == "gn_lost") and
            Value.get(before["sys"], "gnResolver") != Value.get(vars["sys"], "gnResolver")) do
      cannot(n, "a name exchange lost its resolver during a disconnection")
    end

    unseen(w, gone, before, vars, n)

    # (news of a death that the model has not sent when the connection ends)
    unsent =
      for %{key: {_, :unsent, _, _, _} = key, over: {a, b}} <- w.on,
          Enum.sort([a, b]) in cut,
          do: key

    w = lost(w, unsent ++ gone, cut, n)
    # (a signal of a death is there since the death)
    known = for e <- w.on, do: e.key

    w =
      if act in @turns and
           not match?("lib/gla_plus/prelude.ex:" <> _, line.loc),
         do: %{w | stopping: Map.delete(w.stopping, p)},
         else: w

    w = added(w, Enum.reject(added, &(&1 in known)), vars, n)
    w = added(w, Map.get(w.deaths, n, []) -- added, vars, n)
    quiet = NameServers.quiet_downs(w.gn, before, vars, n)

    arrived =
      if arrival do
        Enum.find(w.on, &(&1.key == arrival)) ||
          cannot(n, "the arriving signal is not on its way")
      end

    {step, w} =
      cond do
        NameServers.step?(act) and w.gn.on ->
          step = NameServers.step(act, base, last, before, vars, w, n)

          case act do
            "gn_resolve" -> {Map.merge(step, resolver(vars)), w}
            "gn_cut" -> kept(step, w, cut, before, n)
            _ -> {step, w}
          end

        # (the nodes run with connect_all: false then, and nothing of the
        # trace is about a global name)
        NameServers.left_out?(act) ->
          {%{base | do: :left_out}, w}

        act == "erpc" ->
          {step, w} = arrive(base, arrived, before, w, n)
          ["spawn", worker, _] = out
          {Map.put(step, :worker, name(worker)), w}

        act in ["signal", "killed"] and arrived == nil ->
          {base, w}

        act in ["signal", "killed"] ->
          arrive(base, arrived, before, w, n)

        act in ["node_down", "node_up"] and w.gn.on ->
          cannot(
            n,
            "#{line.text}: a node that stops or starts while the name servers of :global are connected (connect_all: true, or a global name) is not replayed"
          )

        act in ["node_down", "node_up"] ->
          [_, node, _] = out

          {Map.merge(base, %{
             do: if(act == "node_down", do: :node_down, else: :node_up),
             node: term(node)
           }), w}

        act in ["gl_decide", "gl_arrive"] ->
          site = term(last["in"])
          home = place(before, last["p"])

          if act == "gl_decide" do
            NameServers.asked!(w.gn, site, n)
            NameServers.behind!(w.gn, {home, site}, n, "the lock request of #{p}", n)
          else
            NameServers.behind!(w.gn, {site, home}, n, "the lock reply to #{p}", n)
          end

          if act == "gl_decide", do: released(before, last["p"], last["in"], nil, n)
          {lock_packet(base, act, home, site), w}

        act == "gl_down" ->
          {base, w}

        match?(["sys", "gl_reply", _], out) and waiting_for(vars, last["p"]) == "gl_reply" ->
          {base, w}

        act == "gn_resume" and waiting_for(before, last["p"]) in ["node_stop", "node_start"] ->
          {base, w}

        act == "connect" ->
          NameServers.connects!(w.gn, n)
          {%{base | do: :connect} |> Map.put(:links, links(vars)), w}

        # (nothing here holds a scope between the two messages, and a scope
        # that ends takes its node's members with it)
        act == "pg_ends" or
            (act == "pg_sync" and (meeting?(before, last["p"]) or meeting?(vars, last["p"]))) ->
          cannot(
            n,
            "#{line.text}: a scope of :pg is told something between the two messages with which it meets another one, and when those are handled is up to the real scopes"
          )

        act == "pg_sync" ->
          {pg_sync(base, before, vars, last["p"]), w}

        act == "pg_again" ->
          cannot(
            n,
            "#{line.text}: whether a scope of :pg asks a second time, and when it is answered, is up to the real scopes"
          )

        act in ~w(bury late) ->
          {base, w}

        # (the caller has asked, and waits for the answer in the real call
        # since the step in which it began)
        match?(["sys", "gn_done", _], out) ->
          if waiting_for(vars, last["p"]) == "gn_done",
            do: {%{base | do: :gn_waits}, w},
            else: {%{base | do: :gn_done}, w}

        act == "gn_resume" and match?(["sys", "gn_" <> _, _], out) ->
          turn(base, act, last, before, vars, line, w, n, scenario, files)

        # A real pg scope runs on its own. Its spawn and idle loop
        # belong to the model. Bind its pid when start_link returns.
        match?("lib/gla_plus/models/pg.ex:" <> _, line.loc) and
          match?(["sys", "whereis_a", _], out) and choice(vars, last["p"]) == nil ->
          {base, w}

        match?("lib/gla_plus/models/pg.ex:" <> _, line.loc) and match?(["spawn" | _], out) ->
          {base, w}

        match?(["recv", _], out) and pg_scope?(before, last["p"]) ->
          {base, w}

        act in ["gn_insync", "gn_stuck", "gn_erase"] ->
          # (one that changes nothing is left out)
          if match?(["gn_none" | _], last["in"]),
            do: {base, w},
            else:
              cannot(
                n,
                "#{line.text}: the script holds a name server in front of the messages of a whole exchange of names, and cannot put a late one of an earlier session in this place"
              )

        act == "gn_reach" ->
          cannot(n, "#{line.text}: a :global registrar using a stale peer list is not replayed")

        act == "tick" and Enum.any?(w.timers, fn {_, timer} -> out == ["time", timer.at] end) ->
          # (the step in which the timer fires asks for this one first)
          ["time", now] = out
          due = for {_, timer} <- w.timers, timer.at <= now, do: timer.id

          timers =
            Map.new(w.timers, fn {ref, timer} -> {ref, %{timer | due: timer.at <= now}} end)

          {Map.merge(base, %{do: :tick, due: Enum.sort(due)}), %{w | timers: timers}}

        # (it has fired, and its message arrives in a later step: the real
        # one does both there)
        w.local and act == "fire" and
            match?(["timer_sent", {:rec, %{"t" => [_, {:rec, %{"r" => _}}, _]}}], out) ->
          [_, {:rec, %{"t" => [_, {:rec, %{"r" => ref}}, _]}}] = out
          if w.timers[ref] == nil, do: cannot(n, "a timeout without a replayed start_timer")
          {base, put_in(w.timers[ref][:sent], n)}

        act == "fire" and match?(["timer", {:rec, %{"t" => [_, {:rec, %{"r" => _}}, _]}}], out) ->
          [_, {:rec, %{"t" => [_, {:rec, %{"r" => ref}}, _]}}] = out
          timer = w.timers[ref] || cannot(n, "a timeout without a replayed start_timer")

          if timer.proc != p or term(List.last(out)) != {:timeout, :"$ref", timer.msg},
            do: cannot(n, "the timeout differs from the timer that was started")

          {Map.merge(base, %{do: :timer, timer: timer.id, due: timer.due}),
           %{w | timers: Map.delete(w.timers, ref)}}

        act in ["fire", "tick", "stall"] ->
          cannot(
            n,
            "a timer fires here, or time passes: the time limit of a call, of a stop or of a start, Process.sleep, a timeout of a gen_statem or a message sent after a time. Only a short start_timer to self or a timer replaced by a stub can be replayed here."
          )

        act in @turns or (act == "gn_resume" and match?(["sys", "gl_reply", _], out)) ->
          turn(base, act, last, before, vars, line, w, n, scenario, files)

        act == "init" ->
          {base, w}

        true ->
          cannot(n, "#{line.text}: steps of this kind are not replayed (#{act})")
      end

    {step, w} = scopes(step, w, act, last["p"], before, vars, n)
    w = local_early(w, added, before, vars, n)
    breaks = NameServers.breaks(w.gn, before, n)
    step = if quiet == [], do: step, else: Map.put(step, :quiet, quiet)
    step = if breaks == nil, do: step, else: Map.put(step, :breaks, breaks)
    w = %{w | gn: NameServers.track(w.gn, before, vars, n)}

    step =
      if w.gn.on,
        do: Map.put(step, :gn, NameServers.view(vars, w.gn.nodes, w.gn.broken)),
        else: step

    # (a process with a timer waits: what the timer has sent it by then)
    step =
      if match?(["recv", _], out) and w.timed[p],
        do: Map.put(step, :timeouts, timeouts(mailbox(vars, p))),
        else: step

    step =
      if w.local,
        do:
          Map.put(step, :meta, %{
            act: act,
            p: p,
            turn: act in @turns,
            named: named?(out),
            arrives: arrived && arrived.id,
            traps: for({q, _} <- procs(before), trap?(before, q), do: q),
            # (whom it asks something: one that has ended answers at once)
            whom: whom(out),
            # (monitors that found nobody: made here, and told of or taken
            # away here)
            nobody: nobody(vars) -- nobody(before),
            told: nobody(before) -- nobody(vars),
            linked: for({q, _} <- procs(before), {x, _} <- tells(before, q, w.on), do: {q, x}),
            tells: for({q, _} <- step.died, x <- tells(before, q, w.on), do: {q, x})
          }),
        else: step

    w = %{w | gn: late(w.gn, step)}
    {step, %{w | boxes: boxes(w, arrived, before, vars, n)}}
  end

  defp whom(["call", to | _]), do: pids([to])

  defp whom(["sys", op, params]) when op in ["monitor", "link"] and is_list(params),
    do: pids(params)

  defp whom(_), do: []

  defp pids(terms), do: for(t <- terms, {:"$pid", q} <- [term(t)], do: q)

  defp nobody(vars) do
    for {:rec, %{"of" => "noproc", "by" => by, "ref" => ref}} <- mons(vars), do: {name(by), ref}
  end

  # who is told when p ends: a process that monitors it or is linked to it
  defp tells(vars, p, on) do
    {:set, links} = Value.get(vars["sys"], "links")
    {:set, halves} = Value.get(vars["sys"], "flk")
    me = {:mv, to_string(p)}

    downs = for {:rec, %{"of" => ^me, "by" => by}} <- mons(vars), do: {name(by), :down}
    pairs = for {:set, pair} <- links, me in pair, q <- pair -- [me], do: {name(q), :link}
    half = for pair <- halves, me in pair, q <- pair -- [me], do: {name(q), :link}
    asked = for %{kind: :linkreq, from: ^p, to: q} <- on, do: {q, :link}
    Enum.uniq(downs ++ pairs ++ half ++ asked)
  end

  # (sent to a name: who has it is something that others change)
  defp named?([op, to | _]) when op in ["send", "cast", "call"],
    do: not match?({:"$pid", _}, term(to))

  defp named?(["sys", op, params]) when op in ["monitor", "link", "exit"] and is_list(params),
    do: not Enum.any?(params, &match?({:"$pid", _}, term(&1)))

  defp named?(_), do: false

  defp late(gn, step), do: NameServers.late(step, gn)

  # A name server disconnects because another one asked it to: what the
  # processes of its node had sent is ahead of the end of the connection,
  # of whatever kind, and gets there. The model has it arrive later; here
  # it is given to the node before the server handles the request.
  # (Not kept is the news of a death that the model has the node send
  # after that: it is lost with the connection, here as well.)
  defp kept(step, w, [], _before, _n), do: {step, w}

  defp kept(%{over: {to, from}} = step, w, _cut, before, n) do
    kept = for x <- w.on, x.wire, x.over == {from, to}, x.real == nil, do: x
    lost = for x <- w.lost, x.over == {from, to}, x.real == nil, do: x
    void = for x <- Map.get(w.void, {from, to}, []), x.real == nil, do: x

    w =
      Enum.reduce(kept, w, fn x, w ->
        early(
          w,
          x,
          "#{what(x)} was sent before #{from} closed the connection to #{to}, and is there before the end of it; it arrives later in the trace",
          before,
          n
        )
      end)

    case kept do
      [] ->
        {step, w}

      _ ->
        last = Enum.max_by(kept, & &1.id)

        for x <- lost, x.id < last.id do
          cannot(
            n,
            "#{what(x)} is lost with the connection of #{from} and #{to}, and #{what(last)}, which was sent after it over the same connection, is not"
          )
        end

        ahead = for x <- Enum.sort_by(kept ++ void, & &1.id), x.id < last.id, do: want(x)

        {Map.put(step, :kept, %{
           do: :arrive,
           over: {from, to},
           want: want(last),
           early: Enum.uniq(ahead),
           sent: last.born
         }), w}
    end
  end

  # ---- what a pg scope has in its mailbox
  #
  # The model has a queue of updates for each scope and each node they
  # come from, and a step for each update that the scope handles. On the
  # nodes an update is a packet that the script keeps until that step.
  # Two things are with the scope before:
  #
  #   * the end of a connection. A node tells its processes at once, and
  #     the scope then forgets the members of the other node. The script
  #     suspends the scope before the step that ends the connection
  #     (`pause`) and lets it go on at the model's step.
  #   * an update sent before something else that arrives over the same
  #     connection: it arrives too, and the script suspends the scope.
  #     (Known here for a join or leave of scopes that have exchanged
  #     their members before; else found when the script runs.)
  #
  # A suspended scope handles what it has when a process of its node
  # joins or leaves, which is a call to it. From then on the node has
  # what the model has after its later step: a read in between gets no
  # script, and the model's step has nothing left to do.
  defp scopes(step, w, act, p, before, vars, n) do
    old = pending(before)
    new = pending(vars)
    cut = links(before) -- links(vars)
    synced = w.pg.synced

    {queues, synced, pause, step} =
      Enum.reduce(new, {%{}, synced, [], step}, fn {{q, peer} = key, queue},
                                                   {queues, synced, pause, step} ->
        was = Map.get(old, key, [])
        mine = Map.get(w.pg.queues, key, [])

        cond do
          Enum.sort([place(vars, q), term(peer)]) in cut ->
            entry = %{born: n, exact: true, held: n, early: nil, from: term(peer)}

            if queue == [],
              do: {Map.put(queues, key, []), Map.delete(synced, key), pause, step},
              else:
                {Map.put(queues, key, [entry]), Map.delete(synced, key), [name(q) | pause], step}

          act == "pg_sync" and p == q and length(queue) < length(was) ->
            {first, rest} = List.pop_at(mine, 0)

            others =
              for {{^q, _}, list} <- w.pg.queues, e <- list, e != first, e.early != nil, do: e

            step =
              if first != nil and first.early != nil and others != [],
                do: Map.put(%{step | do: :nothing}, :given, first.early),
                else: step

            {Map.put(queues, key, rest), Map.put(synced, key, true), pause, step}

          length(queue) > length(was) ->
            exact =
              match?(%{do: :turn, op: op} when op in ["pg_join", "pg_leave"], step) and
                step[:home] == term(peer) and Map.get(synced, key, false)

            entry = %{born: n, exact: exact, held: nil, early: nil, from: term(peer)}
            added = List.duplicate(entry, length(queue) - length(was))
            {Map.put(queues, key, mine ++ added), synced, pause, step}

          true ->
            {Map.put(queues, key, mine), synced, pause, step}
        end
      end)

    # (an update sent before what arrives here is with the scope now)
    queues =
      case step do
        %{do: :arrive, over: {a, b}, sent: sent} ->
          Map.new(queues, fn {{q, peer}, list} = pair ->
            last = Enum.find_index(Enum.reverse(list), &(&1.exact and &1.born < sent))

            if term(peer) == a and place(vars, q) == b and last != nil do
              {front, back} = Enum.split(list, length(list) - last)
              {{q, peer}, Enum.map(front, &%{&1 | held: &1.held || n}) ++ back}
            else
              pair
            end
          end)

        _ ->
          queues
      end

    queues =
      case step do
        %{do: :turn, op: op, home: home, value: [scope | _]} when op in ["pg_join", "pg_leave"] ->
          q = scope_of(before, scope, home)

          Map.new(queues, fn
            {{^q, _} = key, list} ->
              {key,
               Enum.map(
                 list,
                 &if(&1.held != nil and &1.early == nil, do: %{&1 | early: n}, else: &1)
               )}

            other ->
              other
          end)

        %{do: :turn, op: op, home: home, value: [scope | _]}
        when op in ["pg_members", "pg_groups"] ->
          q = scope_of(before, scope, home)

          for {{^q, _}, list} <- queues, e <- list, e.early != nil do
            cannot(
              n,
              "#{step.proc} reads the members of the scope #{inspect(scope)} on #{home}. On real nodes that scope has handled what it was told of #{e.from} since step #{e.early}: it had that in its mailbox since step #{e.held} (a node tells its processes at once that a connection has ended, and what was sent first over a connection arrives first), and the join or leave of step #{e.early} is a call to the scope, which handles what it has before. The trace has the scope handle it later"
            )
          end

          queues

        _ ->
          queues
      end

    step = if pause == [], do: step, else: Map.put(step, :pause, Enum.sort(pause))
    {step, %{w | pg: %{queues: queues, synced: synced}}}
  end

  defp pending(vars) do
    case vars["pgNet"] do
      {:fun, scopes} ->
        for {q, net} <- scopes,
            {:fun, queues} <- [Value.get(net, "pending")],
            {peer, queue} <- queues,
            into: %{},
            do: {{q, peer}, queue}

      _ ->
        %{}
    end
  end

  # the scope's process on a node
  defp scope_of(vars, scope, node) do
    {:set, scopes} = Value.get(vars["sys"], "pgs")

    Enum.find_value(scopes, fn [s, pid] ->
      term(s) == scope and place(vars, pid) == node and pid
    end)
  end

  # The model starts the program's resolver of a conflict of two names.
  defp resolver(vars) do
    {:rec, job} = Value.get(vars["sys"], "gnResolver")
    worker = job["worker"]
    owners = for key <- ["hi", "lo"], do: {:pid, name(Value.get(job[key], "pid"))}

    %{
      do: :gn_resolve,
      proc: name(worker),
      site: place(vars, worker),
      args: [term(job["name"]) | owners]
    }
  end

  defp lock_packet(base, "gl_decide", site, site),
    do: Map.put(%{base | do: :local_lock}, :site, site)

  defp lock_packet(base, act, home, site) do
    {over, want} =
      if act == "gl_decide",
        do: {{home, site}, {:mail, base.proc, {:name, :global_name_server}}},
        else: {{site, home}, {:lock_reply, :any, base.proc}}

    Map.merge(base, %{do: :arrive, over: over, want: want, early: [], lock: act})
  end

  # A lock server is told at once when the connection to the node of a
  # lock's holder ends, and gives the lock up then. The model has it do
  # so at a later step of its own (`gone` until then). A request for the
  # resource that the model's server refuses because of such a lock is
  # granted by a real one.
  defp released(before, p, site, id, n) do
    {:set, locks} = Value.get(before["sys"], "gl")

    id =
      id ||
        with {:set, calls} <- Value.get(before["sys"], "glCalls"),
             {:rec, call} <-
               Enum.find(calls, fn {:rec, x} ->
                 x["by"] == p and x["site"] == site and x["phase"] == "sent" and
                   term(x["op"]) == :set
               end),
             do: call["id"]

    with {:rec, %{"t" => [res, req]}} <- id do
      others =
        for {:rec, e} <- locks,
            e["site"] == site and e["res"] == res and e["req"] != req,
            alive?(before, name(e["pid"])),
            do: e

      case Enum.split_with(others, & &1["gone"]) do
        {[e | _], []} ->
          cannot(
            n,
            "#{name(p)} asks the lock server of #{term(site)} for #{inspect(term(res))}, which the trace still has held by #{name(e["pid"])}. The connection to the node of #{name(e["pid"])} has ended, and a node tells its processes at once that a connection has ended: the real lock server has given that lock up already (the trace has it do so at a later step, or not at all), and answers this request differently"
          )

        _ ->
          :ok
      end
    end
  end

  defp waiting_for(vars, p) do
    wait = vars["frame"] |> Value.get(p) |> Value.get("wait")
    Value.get(wait, "gn")
  end

  defp pg_scope?(vars, p) do
    {:set, scopes} = Value.get(vars["sys"], "pgs")
    Enum.any?(scopes, fn [_, pid] -> pid == p end)
  end

  defp meeting?(vars, p) do
    case vars["pgNet"] |> Value.get(p) |> Value.get("pg_meet") do
      {:fun, peers} -> Enum.any?(peers, fn {_, m} -> Value.get(m, "pg_held") != {:set, []} end)
      _ -> false
    end
  end

  defp pg_sync(base, before, vars, p) do
    # PgDeliver removes one snapshot from exactly one peer's queue.
    pending = vars["pgNet"] |> Value.get(p) |> Value.get("pending")
    {:fun, queues} = before["pgNet"] |> Value.get(p) |> Value.get("pending")
    {peer, _} = Enum.find(queues, fn {node, queue} -> Value.get(pending, node) != queue end)

    {:set, scopes} = Value.get(vars["sys"], "pgs")
    [scope, ^p] = Enum.find(scopes, fn [_, pid] -> pid == p end)
    {:set, rows} = vars["pgNet"] |> Value.get(p) |> Value.get("seen")
    # PgSeq takes the newest member of each group first.
    groups =
      rows
      |> Enum.sort_by(&List.last/1, :desc)
      |> Enum.group_by(
        fn [_, group, _, _] -> term(group) end,
        fn [_, _, pid, _] -> term(pid) end
      )

    step = Map.merge(base, %{do: :pg_sync, scope: term(scope), groups: groups, from: term(peer)})

    # Members in one position have an order that the trace does not know
    # (PgSettle): how many there are in each position, newest first.
    ties =
      for {group, rows} <- Enum.group_by(rows, &term(Enum.at(&1, 1))),
          sizes = rows |> Enum.frequencies_by(&List.last/1) |> Enum.sort(:desc),
          Enum.any?(sizes, fn {_, n} -> n > 1 end),
          into: %{},
          do: {group, Enum.map(sizes, &elem(&1, 1))}

    if ties == %{}, do: step, else: Map.put(step, :ties, ties)
  end

  defp choice(vars, p) do
    vars["frame"] |> Value.get(p) |> Value.get("env") |> Value.get("gla_choice") |> term()
  end

  # ---- a step of a process

  defp turn(base, act, last, before, vars, line, w, n, scenario, files) do
    p = base.proc
    [out | args] = last["out"]
    dead? = dead(before, p) == nil and dead(vars, p) != nil
    # The server takes the first mailbox entry. StopAsked and AsCall
    # translate it for the trace (a system request or a raw $gen_call).
    # A queued or state-enter event has no corresponding mailbox entry.
    delivery =
      if act == "event" do
        frame = Value.get(before["frame"], last["p"])
        sm = before["sys"] |> Value.get("sm") |> Value.get(last["p"])
        if Value.get(frame, "pc") == "idle" and Value.get(sm, "q") == [], do: "recv", else: act
      else
        act
      end

    input =
      case {delivery, mailbox(before, p)} do
        {"recv", [m | _]} -> m
        _ -> last["in"]
      end

    {others, since} = look(delivery, p, input, before, w, n)

    # (Process.exit/2 is one or the other, with the release of Elixir)
    args = if out == "sys" and hd(args) == "exit_signal", do: ["exit" | tl(args)], else: args

    args =
      if out == "sys" and hd(args) == "pg_leave_strict", do: ["pg_leave" | tl(args)], else: args

    # (the same call of get_members: the trace has the members and no order)
    any_order? = out == "sys" and hd(args) == "pg_members_any"
    args = if any_order?, do: ["pg_members" | tl(args)], else: args

    request = w.requests[n]

    w = if request, do: put_in(w.stopping[p], n), else: w

    internal =
      is_map_key(w.stopping, p) and
        (out == "recv" or (out == "sys" and hd(args) in ["monitor", "stopreq", "demonitor"]))

    prelude = match?("lib/gla_plus/prelude.ex:" <> _, line.loc)
    # The kernel records a local spawn_request as an immediate spawn.
    # A remote one starts a worker later, on the connection.
    rpc = prelude and (out == "spawn" or match?(["erpc", _], args))

    lock =
      match?("lib/gla_plus/models/global.ex:" <> _, line.loc) and
        out == "sys" and hd(args) in ~w(gl_available gl_set gl_del gl_contact gl_reply nodes)

    # (Task reads its own name so: there the file is the reason, below)
    info? =
      out == "sys" and hd(args) == "gla_info_name" and
        not stops?(to_string(line.loc) |> String.split(":") |> hd(), files)

    if not rpc and not internal and not lock and not info? and out == "sys" and
         not is_map_key(ops(scenario), hd(args)),
       do: cannot(n, "#{line.text}: " <> no_stop_at(hd(args)))

    here = not_empty(line.loc)

    # (Process.register/2 is the model's own, and one call of the program)
    here = if args != [] and hd(args) == "register", do: nil, else: here

    protocol =
      prelude and
        (out == "send" or
           (out == "sys" and
              hd(args) in ~w(alias monitor demonitor unalias nodes make_ref start_timer cancel_timer)))

    pg = match?("lib/gla_plus/models/pg.ex:" <> _, here)

    global =
      match?("lib/gla_plus/models/global.ex:" <> _, here) and
        (out == "send" or match?("gn_" <> _, List.first(args)) or
           (out == "chose" and Map.get(w.enumerating, p, 0) > 0))

    here = if request || internal || protocol || rpc || pg || lock || global, do: nil, else: here
    file = here && here |> String.split(":") |> hd()

    if not supervisor?(here) and
         out not in ["ret", "exit", "callexit", "timed_out", "recv"] and file != nil and
         not stops?(file, files),
       do: cannot(n, "#{line.text}: " <> no_stops(file, out))

    {op, value} =
      case {out, args} do
        {"sys", ["erpc", [_, _, {:rec, %{"a" => "spawn"}}]]} ->
          cannot(n, "a remote Node.spawn is not replayed")

        {"sys", ["erpc", [site, _, _]]} ->
          {"erpc", [term(site)]}

        {"sys", [op, [node]]} when op in ["node_stop", "node_start"] ->
          {op, [term(node)]}

        # multi_call receives in reverse request order. Check each tagged
        # monitor before sending, while both the name and node are known.
        {"sys", ["monitor", [_, _, _] = params]} when protocol ->
          case Enum.map(params, &term/1) do
            [:process, {_, _}, [tag: :"$ref"]] = monitor -> {"monitor", monitor}
            _ -> {"monitor", :any}
          end

        {"sys", [op | _]} ->
          {op, :any}

        {"call", [_, req]} ->
          {"call", term(req)}

        {"cast", [_, req]} ->
          {"cast", term(req)}

        {"send", [_, msg]} ->
          {"send", term(msg)}

        {"reply", [_, v]} ->
          {"reply", term(v)}

        {"ret", [v]} ->
          {"ret", term(v)}

        {"recv", _} ->
          {"receive", :any}

        {"spawn", _} ->
          {"spawn", :any}

        {"yield", _} ->
          {"ets", :any}

        {"chose", [_]} ->
          {"choose", :any}

        {"timed_out", _} ->
          {"timed_out", :any}

        {o, [r]} when o in ["exit", "callexit"] ->
          {"ends", if(dead?, do: elem(dead(vars, p), 0), else: term(r))}

        _ ->
          cannot(n, "#{line.text}: steps of this kind are not replayed (#{out})")
      end

    # A server that is started under a global name: the new process
    # registers itself before init/1 (OTP's gen, which has stops of its
    # own for that), and removes the name when init/1 gives no server.
    # Its end is a step of the kernel, without a call of the program.
    pc = before["frame"] |> Value.get(last["p"]) |> Value.get("pc")

    {op, value} =
      cond do
        dead? and pc in ["gla_naming_done", "gla_taken", "gla_unnamed"] ->
          {"ends", elem(dead(vars, p), 0)}

        rpc and out == "spawn" ->
          {"erpc", [place(before, last["p"])]}

        request ->
          {"stop", request}

        internal and act == "receive" ->
          {"ack", :any}

        act == "recv" and out == "exit" and not dead? ->
          {"terminate", value}

        true ->
          {op, value}
      end

    w = if out == "recv", do: put_in(w.waits[p], term(hd(args))), else: w
    links = {links(before), links(vars)}

    # A stop takes the answer to its request (or the end of the process,
    # for its inner monitor) and then waits for the end of the process.
    # When that message is there already, the real caller takes both in
    # one run: the mailbox was compared at the first of the two steps,
    # which has the second message among those before its own.
    {taken?, w} =
      cond do
        op == "ack" ->
          {false, put_in(w.acked[p], mailbox(vars, p))}

        act == "receive" and input in Map.get(w.acked, p, []) ->
          {true, %{w | acked: Map.delete(w.acked, p)}}

        true ->
          {false, %{w | acked: Map.delete(w.acked, p)}}
      end

    step =
      Map.merge(base, %{
        do: :turn,
        op: op,
        value: value,
        answer: if(out == "chose", do: plain(hd(args))),
        loc: if(op not in ["ret", "receive", "timed_out", "ends"], do: here),
        enter: enter(act, last["in"]),
        box: if(taken?, do: nil, else: box(delivery, p, input, before, vars)),
        others: if(taken?, do: [], else: others),
        since: if(not taken?, do: since),
        born: started(vars) -- started(before),
        ends_now: Map.new(base.died, fn {p, _} -> {p, true} end),
        allow: elem(links, 1) -- elem(links, 0),
        forbid: elem(links, 0) -- elem(links, 1)
      })

    unname? = vars["frame"] |> Value.get(last["p"]) |> Value.get("pc") == "gla_unname"
    step = if unname? and op == "ret", do: Map.put(step, :unname, true), else: step

    step =
      if match?("gl_" <> _, op) or match?("pg_" <> _, op),
        do: Map.put(step, :home, place(before, last["p"])),
        else: step

    step =
      case {op, args} do
        {"gl_contact", [_, [id, site, action]]} ->
          %{step | value: [term(site), term(action), term(id)]}

        {"gl_reply", _} ->
          {:set, calls} = Value.get(before["sys"], "glCalls")

          replies =
            for {:rec, x} <- calls,
                x["by"] == last["p"],
                into: %{},
                do: {term(x["site"]), term(x["ok"])}

          %{step | value: [replies]}

        {"gl_" <> _, [_, [id, site]]} ->
          if op in ["gl_set", "gl_del"], do: NameServers.asked!(w.gn, term(site), n)
          if op != "gl_del", do: released(before, last["p"], site, id, n)
          %{step | value: [term(id)], answer: choice(vars, last["p"])}

        {"whereis_a", [_, [scope, _]]} when pg ->
          pid = choice(vars, last["p"])
          %{step | op: "pg_new", value: [term(scope)], answer: {:error, {:already_started, pid}}}

        {"pg_new", [_, [scope, {:rec, %{"p" => pid}}]]} ->
          %{step | value: [term(scope)], born: [name(pid)]}

        {"gn_" <> _, [_, params]} ->
          # Models.Global pairs the resolver with its catch wrapper.
          value =
            case Enum.map(params, &term/1) do
              [name, pid, {:"$fun", :"$fun"}] -> [name, pid, :"$fun"]
              value -> value
            end

          # A blocked call may also consume a message. Check the receive
          # and arguments now and release the caller on GnResume.
          if waiting_for(vars, last["p"]) == op do
            Map.put(%{step | value: value}, :defer, true)
          else
            answer =
              case {op, choice(vars, last["p"])} do
                {"gn_remove", _} -> :ok
                {_, :pending} -> :yes
                {_, result} -> result
              end

            Map.merge(%{step | value: value, answer: answer}, %{
              lets: NameServers.request(op, last["p"], before, vars, w, n),
              pending: choice(vars, last["p"]) == :pending
            })
          end

        {"choose", [entry]} when global ->
          %{step | op: "gn_choice", value: [term(entry)]}

        {"choose", [group]} when pg ->
          %{step | op: "pg_choice", value: [term(group)]}

        {"pg_" <> _, [_, params]} ->
          %{step | value: Enum.map(params, &term/1), answer: choice(vars, last["p"])}

        _ ->
          step
      end

    step = if any_order?, do: Map.put(step, :any_order, true), else: step

    step =
      if match?("pg_" <> _, op) or match?("gn_" <> _, op) do
        env = vars["frame"] |> Value.get(last["p"]) |> Value.get("env")

        case Value.get(env, "gla_raise") do
          [kind, reason] -> Map.put(step, :raises, {term(kind), term(reason)})
          _ when dead? -> Map.put(step, :raises, :uncaught)
          _ -> step
        end
      else
        step
      end

    step =
      case {op, w.waits[p]} do
        {"timed_out", time} when is_integer(time) and time <= 2000 ->
          Map.put(step, :after, time)

        {"timed_out", time} ->
          cannot(
            n,
            "a receive that waits #{inspect(time)} ms gives up when the trace says so, and the nodes have their own clocks"
          )

        _ ->
          step
      end

    {step, w} =
      case {op, args} do
        {"start_timer", [_, [time, dest, msg]]} ->
          ms = term(time)

          if ms not in 0..2000 or term(dest) != {:"$pid", p},
            do: cannot(n, "only a start_timer to self of at most 2000 ms is replayed")

          ref = [last["p"], Value.get(before["refc"], last["p"])]

          timer = %{
            id: n,
            proc: p,
            msg: term(msg),
            at: Value.get(before["sys"], "now") + ms,
            due: false
          }

          w = put_in(w.timed[p], true)

          {Map.merge(step, %{value: [ms, term(dest), term(msg)], timer: n}),
           put_in(w.timers[ref], timer)}

        {"cancel_timer", [_, [{:rec, %{"r" => ref}}]]} ->
          timer = w.timers[ref] || cannot(n, "a cancel without a pending start_timer")

          if timer[:sent],
            do:
              cannot(
                n,
                "the timer that is cancelled has fired at step #{timer.sent}, and its message is still on its way: the script cannot keep the message of a real timer"
              )

          {Map.merge(step, %{timer: timer.id, answer: choice(vars, last["p"])}),
           %{w | timers: Map.delete(w.timers, ref)}}

        {timer, _} when timer in ["start_timer", "cancel_timer"] ->
          cannot(n, "timer options are not replayed")

        _ ->
          {step, w}
      end

    w =
      case step.op do
        "gn_names" when is_list(step.answer) -> put_in(w.enumerating[p], length(step.answer) - 1)
        "gn_choice" -> update_in(w.enumerating[p], &(&1 - 1))
        _ -> w
      end

    cond do
      # the call gives up, and the code around it goes on in the next step
      internal and op != "ack" -> {base, w}
      op != "terminate" and out in ["callexit", "exit"] and not dead? -> {base, w}
      true -> {step, w}
    end
  end

  # What is not replayed of the parts of OTP that the model has as code
  # of its own, in plain words; else the file.
  defp no_stops("lib/gla_plus/models/global.ex", "chose"),
    do:
      "a :global lock that is asked for again after a refusal is not replayed (:global.set_lock or :global.trans with retries other than 0, which is the default). The time between two attempts is random on real nodes, and the model chooses it here"

  defp no_stops("lib/gla_plus/models/" <> name = file, _out) do
    "this step is in GLA+'s own model of #{Path.rootname(name)} (#{file}), and the script does not replay this part of it"
  end

  defp no_stops(file, _out) do
    if Path.basename(file) in ["gen.erl", "sys.erl", "proc_lib.erl"] do
      "a request to a process that goes through OTP's #{Path.rootname(Path.basename(file))} module here is not replayed (:sys.get_state, :sys.replace_state and the like, to a process of any node). Of the requests of OTP the script follows GenServer.call and cast, a stop of a process of another node, multi_call and :erpc"
    else
      "the code is in #{file}, where the script has no stops"
    end
  end

  # an operation of OTP's own code for which the script has no stop
  defp no_stop_at(op) when op in ["start_timer", "send_after", "cancel_timer", "read_timer"],
    do: "only start_timer/3 to self and cancel_timer/1 are replayed"

  defp no_stop_at(op) when op in ["pg_watch", "pg_unwatch"],
    do: "a :pg membership monitor is not replayed"

  defp no_stop_at(_op), do: "the script has no stop at this operation"

  defp ops(scenario), do: scenario |> gates() |> Map.new(fn {_, op} -> {op, true} end)

  # Where the script puts its stops (GlaReplay.Main.instrumented/1): the
  # modules of the scenario's files, and the modules it names with
  # `modules:`, each by the file it was compiled from. Code of other
  # modules that the model runs from their source too (Task, Agent, gen,
  # a dependency that is not named) has none.
  defp sources(scenario) do
    files = Enum.map(scenario.files, &Path.relative_to_cwd(Path.expand(&1)))
    {files, Enum.map(scenario.modules, &source(&1, scenario.ebin))}
  end

  defp source(mod, ebin) do
    with {:ok, beam} <- GlaPlus.Loader.beam(mod, ebin),
         {:ok, {_, [compile_info: info]}} <- :beam_lib.chunks(beam, [:compile_info]),
         source when source != nil <- info[:source] do
      to_string(source)
    else
      _ -> :unknown
    end
  end

  # (A step has the file as the compiler wrote it down, from the directory
  # the module was compiled in, or the path from here: the end of the
  # path of the source either way. A module of which the source is not
  # known may be the one: that is found when the script runs.)
  defp stops?(file, {files, named}) do
    file in files or
      Enum.any?(named, fn source ->
        source == :unknown or source == Path.expand(file) or
          String.ends_with?(source, "/" <> file)
      end)
  end

  # the callback a message is given to, and its first argument
  defp enter("event", {:rec, ev}), do: {:handle_event, {term(ev["type"]), term(ev["content"])}}

  defp enter("recv", {:rec, %{"k" => k, "req" => req}}) when k in ["call", "oddcall"],
    do: {:handle_call, term(req)}

  defp enter("recv", {:rec, %{"k" => "cast", "req" => req}}), do: {:handle_cast, term(req)}
  defp enter("recv", {:rec, m}), do: {:handle_info, message({:rec, m})}
  defp enter(_, _), do: nil

  # what the mailbox has to be like for the process to take what the
  # model's process takes
  defp box("recv", _p, m, _before, _vars), do: {:first, message(m)}
  defp box("resume", _p, m, _before, _vars), do: {:among, message(m)}

  defp box("receive", p, m, before, _vars) do
    ahead = before |> mailbox(p) |> Enum.take_while(&(&1 != m)) |> Enum.map(&message/1)
    {:after, ahead, message(m)}
  end

  defp box("timeout", p, _m, before, _vars),
    do: {:only, before |> mailbox(p) |> Enum.map(&message/1)}

  defp box("fardown", p, _m, before, vars) do
    case mailbox(before, p) -- mailbox(vars, p) do
      [m | _] -> {:among, message(m)}
      [] -> nil
    end
  end

  defp box(_, _, _, _, _), do: nil

  # ---- signals

  # What has come to be on its way in a step and what is not any more.
  defp moved(before, vars) do
    key = fn signal -> {signal_key(signal), Enum.at(signal, 4)} end

    old = before |> doomed() |> Enum.map(key)
    new = vars |> doomed() |> Enum.map(key) |> Enum.sort_by(&elem(&1, 1))

    {Enum.map(new, &elem(&1, 0)) -- Enum.map(old, &elem(&1, 0)),
     Enum.map(old, &elem(&1, 0)) -- Enum.map(new, &elem(&1, 0))}
  end

  @doc false
  def signal_key([to, payload, from, kind, _pos | more]) do
    # Abandoning a request changes its watch, not its place on the wire.
    payload = if kind == "erpc", do: Value.get(payload, "r"), else: payload
    # (a request to link that is void is the same request; the order in
    # which it stands among the others is no part of it)
    payload = if kind in ["linkreq", "unlinkreq"], do: nil, else: payload
    {to, payload, from, kind, List.first(more)}
  end

  # the one that a step of a signal is about
  defp arrived("erpc", _, p, gone, n) do
    Enum.find(gone, fn {_, _, from, kind, _} -> kind == "erpc" and name(from) == p end) ||
      cannot(n, "no spawn request from #{p}")
  end

  defp arrived(act, out, p, gone, n) when act in ["signal", "killed"] do
    kinds =
      case out do
        [mail | _] when mail in ["gla_arrives", "gla_dropped"] -> ["mail"]
        ["signal", "linkreq_gone"] -> ["linkreq"]
        ["signal", "exit"] -> ["exit", "gnexit"]
        ["signal", kind] -> [kind]
        ["exit" | _] -> ["exit", "gnexit", "farexit", "link"]
        ["named" <> _, kind, _] -> [kind]
      end

    found =
      Enum.filter(gone, fn {to, _, from, kind, address} ->
        signal_kind(kind) in kinds and (address != nil or p in [name(to), name(from)])
      end)

    case found do
      [one | _] -> one
      [] -> cannot(n, "the signal that arrives was not found among those on their way")
    end
  end

  defp arrived(_act, _out, _p, _gone, _n), do: nil

  # The signals that are gone without having arrived: lost with the link,
  # or of no use to anybody (their receiver is dead, the monitor was taken
  # away). These are still on the real connection, and nobody minds them.
  defp lost(w, [], _cut, _n), do: %{w | lost: []}

  defp lost(w, gone, cut, n) do
    {retired, on} = Enum.split_with(w.on, &(&1.key in gone))

    Enum.reduce(Enum.reverse(retired), %{w | on: on, lost: []}, fn e, w ->
      lost? = e.wire and Enum.sort(Tuple.to_list(e.over)) in cut
      e = %{e | gone: n, how: if(lost?, do: :lost, else: :void)}
      w = put_in(w.all[e.id], e)

      cond do
        lost? -> %{w | lost: [e | w.lost]}
        e.wire -> update_in(w.void[e.over], &[e | &1 || []])
        true -> w
      end
    end)
  end

  # A monitor, link/1 or unlink/1 that has arrived early makes no
  # difference, but when it is lost in the model, or when the process it is
  # for ends before it arrives.
  defp unseen(w, gone, before, vars, n) do
    for e <- w.on, e.real != nil, e.kind in [:monitor, :linkreq, :unlinkreq] do
      cond do
        e.key in gone and e.kind != :monitor ->
          cannot(n, "#{what(e)} is lost here, and on real nodes it has arrived: " <> w.why[e.id])

        # (an unlink/1: who has made it is told nothing either way)
        e.kind != :unlinkreq and e.key not in gone and dead(before, e.to) == nil and
            dead(vars, e.to) != nil ->
          cannot(
            n,
            "#{e.to} ends here, and on real nodes #{what(e)} has arrived before: " <> w.why[e.id]
          )

        true ->
          :ok
      end
    end
  end

  defp added(w, added, vars, n) do
    Enum.reduce(added, w, fn {to, _, from, kind, address} = key, w ->
      over = {place(vars, from), place(vars, to)}

      # what a node tells its own processes is on no connection: nodeup
      # and nodedown, and noconnection for a monitor or a link
      own? = from == to or elem(over, 0) == elem(over, 1) or kind in ["cutexit", "cutdown"]

      e = %{
        key: key,
        id: w.seq,
        kind: String.to_atom(signal_kind(kind)),
        from: name(from),
        to: name(to),
        address: address && term(address),
        wire: not own?,
        over: if(own?, do: nil, else: over),
        born: if(kind == "monitor", do: Map.get(w.stopping, name(from), n), else: n),
        real: if(own? and not w.local, do: n),
        gone: :infinity,
        how: nil
      }

      %{w | on: w.on ++ [e], all: Map.put(w.all, e.id, e), seq: w.seq + 1}
    end)
  end

  defp signal_kind("cutexit"), do: "farexit"
  defp signal_kind("cutdown"), do: "down"
  defp signal_kind(kind), do: kind

  # how the script knows it among the packets
  defp want(e) do
    case {e.kind, e.address} do
      # the DOWN (noproc) that answers a monitor of a name, or of a pid
      {:down, {:"$pid", gone}} -> {:down, gone, e.to}
      {:down, _} -> {:down, e.from, e.to}
      {kind, {:"$pid", p}} -> {kind, e.from, p}
      {kind, {name, _node}} -> {kind, e.from, {:name, name}}
      {kind, nil} -> {kind, e.from, e.to}
    end
  end

  # A signal arrives. On a connection, what was sent before it arrives
  # first: that is early, and has to be harmless.
  defp arrive(base, e, before, w, n) do
    w = %{w | on: List.delete(w.on, e)}
    w = put_in(w.all[e.id], %{e | gone: n, how: :arrived})
    w = update_in(w.last_arrived[e.over], &max(&1 || -1, e.id))

    cond do
      # (real nodes have had it since it was made, or it came early)
      not e.wire or e.real != nil ->
        {base, came(w, e)}

      Map.get(w.gn.cuts, Enum.sort(Tuple.to_list(e.over)), 0) > e.born ->
        cannot(
          n,
          "#{what(e)} arrives over a connection that has ended since it was sent (step #{e.born}): the script ends a connection on both nodes at once, with what is on it"
        )

      true ->
        NameServers.behind!(w.gn, e.over, e.born, what(e), n)
        ahead = for x <- w.on, x.wire, x.over == e.over, x.id < e.id, x.real == nil, do: x
        # (what nobody waits for any more is still on the connection)
        void =
          Map.get(w.void, e.over, []) |> Enum.filter(&(&1.id < e.id)) |> Enum.sort_by(& &1.id)

        w =
          Enum.reduce(ahead, w, fn x, w ->
            early(
              w,
              x,
              "#{what(x)} was sent before #{what(e)} over the same connection, and arrives later in the trace",
              before,
              n
            )
          end)

        step =
          Map.merge(base, %{
            do: :arrive,
            over: e.over,
            want: want(e),
            early: Enum.uniq(Enum.map(ahead ++ void, &want/1)),
            sent: e.born
          })

        {step, w}
    end
  end

  # it was in the real mailbox before; now it is in the model's too
  defp came(w, e), do: update_in(w.early[e.to], &List.delete(&1 || [], e.id))

  # `x` arrives now, before the trace has it (`why`)
  defp early(w, x, why, before, n) do
    case {x.kind, trap?(before, x.to)} do
      {:monitor, _} -> :ok
      {:mail, _} -> :ok
      {:down, _} -> :ok
      {:farexit, true} -> :ok
      # (nobody can tell when, unless the link or the process goes: unseen)
      {:linkreq, _} -> :ok
      {:unlinkreq, _} -> :ok
      _ -> cannot(n, why)
    end

    x = %{x | real: n}
    on = Enum.map(w.on, &if(&1.id == x.id, do: x, else: &1))
    w = %{w | on: on, all: Map.put(w.all, x.id, x)}

    if x.kind in [:monitor, :linkreq, :unlinkreq],
      do: put_in(w.why[x.id], why),
      else: note_early(w, x, why)
  end

  # Signals a node gives to its own processes at once: they are in the
  # real mailbox from this step on, whenever the model's arrive.
  defp local_early(%{local: true} = w, _added, _before, _vars, _n), do: w

  defp local_early(w, added, before, vars, n) do
    Enum.reduce(w.on, w, fn e, w ->
      if e.born == n and not e.wire and e.key in added do
        why =
          "a node tells its processes at once that a connection has ended or is there: #{what(e)} is there since step #{n}"

        if e.kind == :farexit and not trap?(vars, e.to) and alive?(before, e.to),
          do: note_kill(w, e, why),
          else: note_early(w, e, why)
      else
        w
      end
    end)
  end

  defp note_early(w, e, why) do
    w = update_in(w.early[e.to], &((&1 || []) ++ [e.id]))
    put_in(w.why[e.id], why)
  end

  defp note_kill(w, e, why) do
    w = note_early(w, e, why)
    %{w | kills: [e.id | w.kills]}
  end

  # A process looks into its mailbox (or goes on at all): what is there on
  # real nodes and not in the model, or in another order, must make no
  # difference. (A call waits for its own reply or DOWN and passes over
  # all else.)
  defp look(act, p, message, before, w, n) do
    for id <- w.kills do
      e = Map.fetch!(w.all, id)

      cond do
        e.gone < n ->
          :ok

        e.to == p ->
          cannot(n, "#{p} goes on, and on real nodes it has ended: " <> w.why[id])

        watched?(before, e.to) ->
          cannot(
            n,
            "#{p} goes on, and on real nodes others know of the end of #{e.to}: " <> w.why[id]
          )

        true ->
          :ok
      end
    end

    early =
      for id <- Map.get(w.early, p, []),
          e = Map.fetch!(w.all, id),
          do: {e.real, w.why[id]}

    case act do
      "timeout" when early != [] ->
        cannot(
          n,
          "a receive of #{p} gives up, and on real nodes there is a message it may take: " <>
            elem(hd(early), 1)
        )

      act when act in ["recv", "receive"] ->
        # the message that is taken, those before it in the model, and
        # those behind it
        box = Enum.zip(mailbox(before, p), Map.get(w.boxes, p, []))
        {_, [{_, since} | behind]} = Enum.split_while(box, fn {m, _} -> m != message end)

        others =
          for({real, why} <- early, real <= since, do: "another one is before it: " <> why) ++
            for {m, real} <- behind,
                real < since,
                do:
                  "#{inspect(message(m))} is before it since step #{real}: a node tells its processes at once that a connection has ended or is there, and what one node sends to another arrives in the order in which it was sent"

        # Monitoring a missing local name can put a DOWN in the
        # mailbox before the model takes its LateDown step. A selective
        # receive must leave it there (passed_over in the script).
        late =
          for {:rec, %{"of" => "noproc", "by" => by}} <- mons(before),
              # (with async_signals: :all the steps are ordered by it)
              act == "receive" and name(by) == p and not w.local,
              do: "the DOWN of a monitor that found nobody can already be there"

        # (a server takes the first; a receive can pass over the others, and
        # the script looks that it does)
        if act == "recv" and others != [],
          do: cannot(n, "#{p} takes a message, and on real nodes " <> hd(others))

        {others ++ late, since}

      "resume" ->
        since =
          Enum.zip(mailbox(before, p), Map.get(w.boxes, p, []))
          |> Enum.find_value(fn {m, at} -> if m == message, do: at end)

        {[], since}

      _ ->
        {[], nil}
    end
  end

  # Since which step each message of the model's mailboxes is in the real
  # ones: since the one that puts it there, or an earlier one (`early`).
  defp boxes(w, e, before, vars, n) do
    since = if e && e.real, do: e.real, else: n

    for {p, _} <- procs(vars), into: %{} do
      new = mailbox(vars, p)

      {_, left} =
        Enum.reduce(Enum.zip(mailbox(before, p), Map.get(w.boxes, p, [])), {new, []}, fn {m, real},
                                                                                         {rest,
                                                                                          acc} ->
          case rest do
            [^m | rest] -> {rest, [real | acc]}
            _ -> {rest, acc}
          end
        end)

      {p, Enum.reverse(left) ++ List.duplicate(since, length(new) - length(left))}
    end
  end

  # whether anybody is told when p ends
  defp watched?(vars, p) do
    mons = mons(vars)
    {:set, links} = Value.get(vars["sys"], "links")
    {:set, halves} = Value.get(vars["sys"], "flk")
    p = {:mv, to_string(p)}

    Enum.any?(mons, fn {:rec, m} -> m["of"] == p end) or
      Enum.any?(links, fn {:set, pair} -> p in pair end) or Enum.any?(halves, &(p in &1))
  end

  @doc false
  def what(%{kind: :mail, from: p, to: p}), do: "the nodeup or nodedown message of #{p}"
  def what(%{kind: :mail} = e), do: "the message of #{e.from} to #{to(e)}"
  def what(%{kind: :monitor} = e), do: "the monitor of #{e.from} for #{to(e)}"
  def what(%{kind: :down} = e), do: "the DOWN message to #{e.to} for #{e.from}"
  def what(%{kind: :farexit} = e), do: "the exit signal of the link to #{e.to} from #{e.from}"
  def what(%{kind: :linkreq} = e), do: "the link of #{e.from} to #{e.to}"
  def what(%{kind: :unlinkreq} = e), do: "the unlink of #{e.from} from #{e.to}"
  def what(e), do: "the signal (#{e.kind}) of #{e.from} to #{e.to}"

  defp to(e), do: if(e.address, do: inspect(e.address), else: e.to)

  # ---------------------------------------------------------------------
  # Reading a state of the model

  @doc false
  def doomed(vars) do
    {:set, entries} = Value.get(vars["sys"], "doomed")
    entries
  end

  defp global_names(vars) do
    {:set, rows} = Value.get(vars["sys"], "gn")

    for {:rec, row} <- rows, into: %{} do
      {{term(row["site"]), term(row["name"])}, {:"$pid", name(row["pid"])}}
    end
  end

  @doc false
  def links(vars) do
    {:set, pairs} = Value.get(vars["sys"], "conn")

    pairs
    |> Enum.map(fn {:set, pair} -> pair |> Enum.map(&term/1) |> Enum.sort() end)
    |> Enum.sort()
  end

  defp mons(vars) do
    {:set, mons} = Value.get(vars["sys"], "mons")
    mons
  end

  @doc false
  def place(vars, p) do
    # (a scenario without nodes: has no places)
    case Value.get(vars["sys"], "place") do
      {:fun, [_ | _]} = places -> term(Value.get(places, p))
      _ -> @nowhere
    end
  end

  defp trap?(vars, p) do
    {:set, trap} = Value.get(vars["sys"], "trap")
    {:mv, to_string(p)} in trap
  end

  defp mailbox(vars, p), do: Value.get(vars["mbox"], {:mv, to_string(p)}) || []

  defp procs(vars) do
    {:fun, pairs} = vars["status"]
    for {{:mv, p}, s} <- pairs, do: {String.to_atom(p), s}
  end

  # the processes started during the run so far, in their order
  defp started(vars) do
    for({p, _} <- procs(vars), to_string(p) =~ ~r/^spawned\d+$/, born?(vars, p), do: p)
    |> Enum.sort_by(
      &(&1
        |> to_string()
        |> String.replace_prefix("spawned", "")
        |> String.to_integer())
    )
  end

  # Only the kernel tags its own lifecycle records with lc. A program
  # can exit with the same atom and still counts as having run.
  defp status(vars, p) do
    case Value.get(vars["status"], {:mv, to_string(p)}) do
      {:rec, %{"lc" => true, "reason" => {:rec, %{"a" => "$unborn"}}}} -> nil
      {:rec, status} -> status
      _ -> nil
    end
  end

  defp born?(vars, p), do: status(vars, p) != nil

  @doc false
  def alive?(vars, p), do: match?(%{"alive" => true}, status(vars, p))

  defp dead(vars, p) do
    case status(vars, p) do
      %{"alive" => false, "reason" => reason} -> {term(reason)}
      _ -> nil
    end
  end

  defp died(before, vars) do
    for {p, _} <- procs(vars),
        dead(before, p) == nil,
        reason = dead(vars, p),
        do: {p, elem(reason, 0)}
  end

  defp result(vars, p), do: term(Value.get(vars["result"], {:mv, to_string(p)}))

  @doc false
  def name({:mv, name}), do: String.to_atom(name)
  def name(_), do: :nodes

  defp not_empty(s) when s in [nil, ""], do: nil
  defp not_empty(s), do: s

  # A message as the real mailbox has it.
  @doc false
  def message({:rec, %{"k" => "stop"} = m}),
    do: {:system, {{:"$pid", name(m["from"])}, :"$ref"}, {:terminate, term(m["reason"])}}

  def message({:rec, %{"k" => "call"} = m}),
    do: {:"$gen_call", {{:"$pid", name(m["from"])}, :"$ref"}, term(m["req"])}

  def message({:rec, %{"k" => "cast"} = m}), do: {:"$gen_cast", term(m["req"])}
  def message({:rec, %{"k" => "reply"} = m}), do: {:"$ref", term(m["val"])}
  def message({:rec, %{"msg" => msg}}), do: term(msg)
  def message(_), do: :"$unknown"

  # A term of the model as GlaReplay.Main.norm/2 writes one of the nodes.
  @doc false
  def term(value) do
    case value do
      {:rec, %{"p" => p}} ->
        {:"$pid", name(p)}

      {:rec, %{"r" => _}} ->
        :"$ref"

      {:rec, %{"e" => _}} ->
        :"$ref"

      {:rec, %{"f" => _}} ->
        :"$fun"

      {:rec, %{"i" => n}} ->
        n

      {:rec, %{"a" => a}} ->
        String.to_atom(a)

      {:rec, %{"b" => _}} ->
        Value.to_elixir(value)

      {:rec, %{"fn" => _}} ->
        Value.to_elixir(value)

      {:rec, %{"t" => es}} ->
        es |> Enum.map(&term/1) |> stack() |> List.to_tuple()

      {:rec, %{"l" => es}} ->
        Enum.map(es, &term/1)

      {:rec, %{"il" => [_], "it" => {:rec, %{"r" => _}}}} ->
        :"$ref"

      {:rec, %{"il" => es, "it" => t}} ->
        Enum.map(es, &term/1) ++ term(t)

      {:rec, %{"m" => {:fun, pairs}}} ->
        Map.new(pairs, fn {k, v} -> {term(k), term(v)} end)

      {:rec, %{"m" => list}} when is_list(list) ->
        list |> Enum.with_index(1) |> Map.new(fn {v, i} -> {i, term(v)} end)

      {:mv, p} ->
        {:"$pid", String.to_atom(p)}

      _ ->
        :"$unknown"
    end
  end

  # (the second part of a reason: a stack trace of the model is empty or
  # partial)
  defp stack([reason, [{_, _, _, _} | _] = list]) do
    frame? = fn
      {m, f, a, i} when is_atom(m) and is_atom(f) -> (is_integer(a) or is_list(a)) and is_list(i)
      _ -> false
    end

    [reason, if(Enum.all?(list, frame?), do: [], else: list)]
  end

  defp stack(list), do: list

  # (as the program is given it: a process by {:pid, name})
  @doc false
  def plain(value) do
    case Value.to_elixir(value) do
      {:pid, p} when is_binary(p) -> {:pid, String.to_atom(p)}
      other -> other
    end
  end
end
