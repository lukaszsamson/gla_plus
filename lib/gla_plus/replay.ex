defmodule GlaPlus.Replay do
  @moduledoc """
  A counterexample as a script for the BEAM.

  `script/3` writes a standalone Elixir script that starts the scenario's
  servers and clients as real processes and lets them run **one at a
  time, in the order of the trace**: every process is suspended
  (`:erlang.suspend_process/1`) except the one whose turn it is, and a
  turn lasts until that process waits in a receive or is gone.

  That is coarser than the model, where a turn can end between two sends
  of the same process. A trace that needs such a cut is not reproduced by
  this script, and the script says what it observed either way: it prints
  what every client ended with (a value, an exit, or "still waiting") and
  compares that with what the caller expects. If a client in `keep_alive`
  returns and then dies, its exit is what the script reports.

  All processes of the scenario exist before the first turn, as in the
  model, so the argument of a server can name (`{:pid, name}`) one that
  is listed after it, and two servers can name each other. The `init/1`
  of a server runs in its first turn.

  Processes started during the run (`spawn`, a started GenServer, a
  supervisor's children) take turns too. The script runs on one
  scheduler with itself at the highest priority and traces spawns: a
  new process is suspended before it has run anything, and gets the
  model's name for it (`spawned1`, `spawned2`, ... in the order they are
  started). That holds while the BEAM starts the same processes as the
  model does. The helper process of `proc_lib:stop/3` (`GenServer.stop`),
  which the model does not have, is left alone. Where the library starts
  another one the model does not have (the partitions of a `Registry`)
  the names shift; a turn that names a process that does not exist ends
  the script with `COULD NOT REPLAY`.

  What it does not do: timers fire by the real clock, not by the trace;
  stubs of the scenario are not applied (the script runs the real
  modules), so it is for scenarios without stubs.

  The verdict (`REPRODUCED` or `NOT REPRODUCED`) is about the
  expectation the caller gives, and needs a counterexample: a result
  without a trace has no schedule to reproduce. The script does not ask for
  the property and does not compare the steps: an expectation that a run
  without the violation meets too gives `REPRODUCED` and shows nothing.
  Without an expectation
  the script prints what it observed and `NO VERDICT`. "Still waiting" means: not finished when the
  script looked, `wait` milliseconds (300 by default) after the last
  turn. That is an observation, not a proof that the client waits for
  ever.

  The script puts the compiled code of the project it was written in
  (and the scenario's `ebin` directories) on the code path itself:

      elixir replay.exs

  ## Scenarios with `async_signals: :all`

  Without `nodes:` such a counterexample is replayed as below, on one
  started node: step by step, each compared, and with the property asked.
  A message inside a node is with its receiver when it is sent. Where the
  trace has it arrive later, the script takes the step that sends it later, or,
  if that does not do, keeps the message of a `send`, a `GenServer.cast/2` or a
  `GenServer.reply/2` until then. A trace that needs more than that
  is refused; so is a scenario that has `nodes:` too. See
  `GlaPlus.Replay.Local`.

  A run in which a message was kept ends with `REPRODUCED WITH DELAYED
  MESSAGES` (or `OUTCOME MATCHED WITH DELAYED MESSAGES`): Erlang guarantees the
  order of the signals of one process to another and no more, so it allows the
  delay, and a current OTP may show it rarely or never on one node. Without
  these words the run is one that the program has on the BEAM by itself.

  ## Scenarios with `nodes:`

  The script starts a real node for each node of the scenario and takes
  the trace step by step: a process runs from one call that others can
  notice to the next, and what one node sends to another is kept by the
  script until the trace says that it arrives, or that the link is gone.
  It sends the program's processes nothing of its own; what it does to
  the nodes besides passing packets on (a process of its own on each, a
  request for the state of the `:global` name server and of `:pg` scopes,
  suspended scopes, a lock request to a node's own name server that it
  sends at the trace's step) is in `GlaPlus.Replay.Nodes`. Each step is compared with
  what the process really did, and the end with the model's last state:
  no expectation is needed here, and one that is given has to be met too.

  The last line says what the run has shown. `REPRODUCED` is for a
  property that the script asks of the nodes: a function of the scenario
  (`finally:`, `invariants:`), which has to be false for what the nodes
  have (the one the counterexample is of: `violated` of the result),
  `Deadlock` and `NoCrash`. For every other property (`checks:`, among
  them `:one_outcome`, which is about two runs; invariants and properties
  of TLA+) a run that matches ends with `OUTCOME MATCHED`: the steps and
  the end were the model's, and the property was not asked. See
  `GlaPlus.Replay.Nodes`.

  `REPRODUCED` does not mean that every transition of the trace was
  confirmed. At a step the script compares the operation and its line, the
  message or returned value, what is taken from the mailbox, who has ended
  and which nodes are connected. It does not compare to whom a message is
  sent (only where it arrives on another node or is taken), the arguments
  and results of calls such as `Process.monitor/1`, `Process.whereis/1` or
  a use of ETS, signals inside one node, a signal that nobody looks at
  afterwards, or what is left in mailboxes, tables and connections at the
  end. That the run is over (`finished`) is the model's word. The guide
  "Distributed scenarios" has the list for each verdict.

  A trace that is known not to be possible like that gets no script:
  `script/3` raises "cannot replay this trace: step N: ..." or "cannot
  replay this scenario: ...". Direct calls to clocks and timers in the
  instrumented modules can use the scenario's stubs. Replay follows
  `:global` locks and transactions and checks `:pg` membership on real
  scopes. It follows `:gen_statem` callbacks, `:global` names on two
  nodes, or on three with `connect_all: true` (each step of a name server
  is one message that the real one handles), `:rpc`, `:erpc` and real
  `:erlang.start_timer/3` timers to self of up to 2000 ms. A timer with
  other steps before it fires or is cancelled needs a delay of at least
  1000 ms. Not replayed are other stubs, lock retry delays, `Registry`,
  local `GenServer.stop`, state timeouts, `send_after`, the time of a
  call, a receive that gives up after more than two seconds, orders
  that real connections cannot have, and some orders of the name servers
  that the script cannot force. What the script only
  sees when it runs ends it with `COULD NOT REPLAY: step N: ...`, which is
  the last line for an error of the script itself too. A program that compares `node()` with
  the names of the scenario sees other names here (`:"left-1a2b@..."`),
  also in the arguments of the scenario.

  The nodes listen on the loopback interface, without epmd, with a random
  cookie that is in no argument, and end with the script, however it
  ends. Exit status: 0 reproduced or outcome matched, 1 not reproduced,
  3 could not replay, 143 or 131 killed (`SIGTERM`, `SIGQUIT`). A signal
  that comes before the first line of the script, while Elixir starts, is
  OTP's to handle, which ends with 0 and prints no verdict: status 0 is a
  result only with a verdict in the last line.
  """

  alias GlaPlus.Scenario

  # Where compiled code other than Erlang's and Elixir's own is: the
  # scenario's `ebin` directories and the code path of the project the
  # check ran in.
  defp code_paths(scenario) do
    cwd = File.cwd!()
    own = [to_string(:code.lib_dir()), Path.dirname(to_string(:code.lib_dir(:elixir)))]

    named =
      scenario.modules ++
        for({_, {mod, _}} <- scenario.servers ++ scenario.statems, do: mod) ++
        for {_, {mod, _, _}} <- scenario.clients, do: mod

    project =
      for dir <- :code.get_path(),
          dir = to_string(dir),
          Path.type(dir) == :absolute,
          not Enum.any?(own, &String.starts_with?(dir, &1 <> "/")),
          # (the checker itself is not part of the program)
          Path.basename(Path.dirname(dir)) != "gla_plus",
          # below the directory the script is run from: all of it, by
          # its relative path. Elsewhere (the build of an umbrella, a
          # build root of its own): what holds a module of the scenario.
          String.starts_with?(dir, cwd <> "/") or
            Enum.any?(named, &File.exists?(Path.join(dir, "#{&1}.beam"))),
          do: Path.relative_to(dir, cwd)

    Enum.uniq(Enum.map(scenario.ebin, &Path.relative_to(Path.expand(&1), cwd)) ++ project)
  end

  @doc """
  The text of the script. `result` is a `%GlaPlus.Check{}` with a trace,
  `scenario` the scenario it came from (a map, as given to
  `GlaPlus.Check.run/1`), `expect` what the clients are expected to end
  with: `name: :waiting`, `name: {:ok, value}` or `name: {:exit, reason}`;
  clients not named are only printed. For a server of the scenario,
  `name: {:state, value}` is the state it is expected to have at the
  end; the script prints the state of every server that is still alive.
  `{:pid, name}` in a value stands for the pid of that process.
  Without `expect`, the scenario's own `replay:` is used.
  """
  @spec script(GlaPlus.Check.t(), Scenario.t() | map(), keyword()) :: String.t()
  def script(result, scenario, expect \\ []) do
    scenario = Scenario.new(scenario)

    kind = Map.get(Map.get(result, :violated) || %{}, :kind)

    if kind in [:eventually, :leads_to] do
      raise ArgumentError,
            "a counterexample of #{kind}: is a run in which something never happens, and a script that ends cannot show that"
    end

    if scenario.async_signals == :all and scenario.nodes != [] do
      raise ArgumentError,
            "cannot replay this scenario: async_signals: :all on several nodes (the script orders the signals inside a node, or those between nodes, and not both)"
    end

    async? = scenario.async_signals == :all

    if scenario.nodes == [] and not async? and map_size(scenario.stubs) > 0 do
      raise ArgumentError, "replay is for scenarios without stubs"
    end

    if scenario.app_env != [] do
      raise ArgumentError,
            "replay is for scenarios without app_env: (the script does not set an application environment)"
    end

    if scenario.nodes == [] and not async?,
      do: one_node(result, scenario, expect),
      else: nodes(result, scenario, expect)
  end

  defp nodes(result, scenario, expect) do
    expect = if expect == [], do: scenario.replay, else: expect
    GlaPlus.Replay.Nodes.script(result, scenario, expect, code_paths(scenario))
  end

  defp one_node(result, scenario, expect) do
    names =
      Keyword.keys(scenario.servers) ++
        Keyword.keys(scenario.statems) ++ Keyword.keys(scenario.clients)

    expect = if expect == [], do: scenario.replay, else: expect
    wait = Keyword.get(expect, :wait, 300)
    expect = Keyword.delete(expect, :wait)

    # a verdict is about a counterexample: without one there is no
    # schedule that the model says leads somewhere
    if expect != [] and (result.kind != :counterexample or result.trace in [nil, []]) do
      raise ArgumentError,
            "replay gives a verdict for a counterexample with a trace; this result is #{inspect(result.kind)}. Without an expectation the script only reports what it observes."
    end

    servers = Keyword.keys(scenario.servers)

    for {c, e} <- expect do
      unless ((c in names or to_string(c) =~ ~r/^spawned\d+$/) and
                (e == :waiting or match?({:ok, _}, e) or match?({:exit, _}, e))) or
               (c in servers and match?({:state, _}, e)) do
        raise ArgumentError,
              "replay expects `process: :waiting | {:ok, value} | {:exit, reason}` for processes of the scenario, or `server: {:state, value}`, got #{inspect({c, e})}"
      end
    end

    # the processes in the order of their turns, without the steps the
    # runtime takes by itself (signals, timers, the clock)
    steps =
      (result.trace || [])
      |> Enum.reject(
        &(&1.text =~
            ~r/^(killed by an exit signal|receives a .* signal|is dead:|timer:|time passes:|nothing can run:)/)
      )
      |> Enum.map(&String.to_atom(String.trim(&1.proc)))
      |> Enum.dedup()

    # (processes started during the run are named spawned1, spawned2, ...)
    turns = Enum.filter(steps, &(&1 in names or to_string(&1) =~ ~r/^spawned\d+$/))

    gens =
      for({name, spec} <- scenario.servers, do: {name, :gen_server, spec}) ++
        for {name, spec} <- scenario.statems, do: {name, :gen_statem, spec}

    # (loading a module looks like the end of a turn)
    loaded =
      Enum.uniq(
        for({_, gen, {mod, _}} <- gens, m <- [gen, mod], do: m) ++
          for({_, {mod, _, _}} <- scenario.clients, do: mod) ++ scenario.modules
      )

    """
    # GENERATED by GlaPlus.Replay from the #{if result.kind == :counterexample, do: "counterexample", else: "result (#{result.kind})"} of scenario
    # #{inspect(scenario.name)}#{if result.property, do: " (#{result.property})", else: ""}.
    #
    # The processes run one at a time, in the order of the trace:
    #   #{turns |> Enum.map_join(" ", &to_string/1) |> wrap()}
    #
    # Run from the directory the scenario's files are relative to:
    #   elixir THIS_FILE

    #{killed()}
    # The compiled code the scenario's modules were read from (this
    # project's applications and its dependencies, as they were when the
    # script was written) is put at the end of the code path here: what
    # is given with -pa comes first, so the same schedule can be run on
    # another build of a library. The applications are not started.
    for dir <- #{inspect(code_paths(scenario), limit: :infinity)}, File.dir?(dir), do: Code.append_path(dir)
    #{Enum.map_join(scenario.files, "\n", &"Code.require_file(#{inspect(Path.relative_to_cwd(Path.expand(&1)))})")}

    defmodule GlaReplay do
      # A process the library starts for its own use and that the model
      # does not have (the helper of proc_lib:stop/3): it is left to run
      # and gets no name.
      defp helper?({:erlang, :apply, [f, _]}) when is_function(f),
        do: :erlang.fun_info(f, :module) == {:module, :proc_lib}

      defp helper?(_), do: false

      # A process that was started: suspended at once (this process has
      # the highest priority and there is one scheduler, so the new one
      # has not run yet) and remembered in the order of the starts.
      defp note(child, mfa) do
        unless helper?(mfa) do
          suspend(child)
          Process.monitor(child)
          Process.put(:gla_spawned, Process.get(:gla_spawned, []) ++ [child])
        end
      end

      # The processes by name: those of the scenario, and those started
      # during the run as spawned1, spawned2, ... in the order they started.
      def started(pids) do
        receive do
          {:trace, _parent, :spawn, child, mfa} ->
            note(child, mfa)
            started(pids)

          {:trace, _, _, _} ->
            started(pids)

          {:trace, _, _, _, _} ->
            started(pids)
        after
          0 ->
            Process.get(:gla_spawned, [])
            |> Enum.with_index(1)
            |> Enum.reduce(pids, fn {pid, n}, acc -> Map.put(acc, :"spawned\#{n}", pid) end)
        end
      end

      # a turn: only `name` runs, until it waits in a receive or is gone
      def turn(name, pids) do
        pids = started(pids)

        case pids[name] do
          nil ->
            Process.put(:gla_missing, [name | Process.get(:gla_missing, [])])
            pids

          pid ->
            for {_, p} <- pids, p != pid, Process.alive?(p), do: suspend(p)
            if Process.alive?(pid), do: resume(pid)
            settle(pid, 0, pids)
        end
      end

      defp settle(pid, quiet, pids) do
        receive do
          {:trace, _parent, :spawn, child, mfa} ->
            note(child, mfa)
            settle(pid, 0, pids)
        after
          2 ->
            case Process.info(pid, [:status, :message_queue_len]) do
              nil -> started(pids)
              [status: :waiting, message_queue_len: _] when quiet >= 3 -> started(pids)
              [status: :waiting, message_queue_len: _] -> settle(pid, quiet + 1, pids)
              _ -> settle(pid, 0, pids)
            end
        end
      end

      def watch(pid), do: :erlang.trace(pid, true, [:procs, :set_on_spawn, {:tracer, self()}])

      # A server or state machine: exists, and has its pid, before its
      # init/1 runs, as in the model. It waits for its argument, which can
      # name every process of the scenario, and goes on in its first turn
      # as a process does that GenServer.start or :gen_statem.start has
      # spawned.
      def server(gen) do
        me = self()

        pid =
          :proc_lib.spawn(fn ->
            receive do
              {:gla_init, mod, arg} -> :gen.init_it(gen, me, :self, mod, arg, [])
            end
          end)

        suspend(pid)
        pid
      end

      def suspend(pid) do
        :erlang.suspend_process(pid, [:unless_suspending])
      catch
        _, _ -> :ok
      end

      def resume(pid) do
        :erlang.resume_process(pid)
      catch
        _, _ -> :ok
      end

      # a client: waits to be told what to run, says what it returned, and
      # ends (or stays, when the scenario keeps it alive)
      def client(parent, name, keep) do
        spawn(fn ->
          receive do
            {:run, fun} ->
              send(parent, {:done, name, fun.()})
              if keep, do: receive(do: (:gla_never_sent -> :ok))
          end
        end)
      end
    end

    # one scheduler, and this process before all others: a process that is
    # started does not run before it has been suspended
    :erlang.system_flag(:schedulers_online, 1)
    Process.flag(:priority, :max)
    Process.flag(:trap_exit, true)
    me = self()

    # clients exist first (servers and other clients may be given their pids)
    #{Enum.map_join(scenario.clients, "\n", fn {name, _} -> "#{var(name)} = GlaReplay.client(me, #{inspect(name)}, #{name in scenario.keep_alive})\nGlaReplay.suspend(#{var(name)})" end)}

    # and so do the servers: an argument can name one that is listed later
    #{Enum.map_join(gens, "\n", fn {name, gen, _} -> "#{var(name)} = GlaReplay.server(#{inspect(gen)})" end)}

    # init/1 runs in the first turn of its process
    #{Enum.map_join(gens, "\n", fn {name, _, {mod, arg}} -> "send(#{var(name)}, {:gla_init, #{inspect(mod)}, #{code(arg, names)}})\nProcess.monitor(#{var(name)})\nGlaReplay.watch(#{var(name)})" end)}

    # the names the scenario registers
    #{Enum.map_join(scenario.registered, "\n", fn name -> "Process.register(#{var(name)}, #{inspect(name)})" end)}

    #{Enum.map_join(scenario.clients, "\n", fn {name, {mod, fun, args}} -> "send(#{var(name)}, {:run, fn -> #{inspect(mod)}.#{fun}(#{Enum.map_join(args, ", ", &code(&1, names))}) end})\nProcess.monitor(#{var(name)})\nGlaReplay.watch(#{var(name)})" end)}

    pids = %{#{Enum.map_join(names, ", ", &"#{&1}: #{var(&1)}")}}
    Enum.each(#{inspect(loaded, limit: :infinity)}, &Code.ensure_loaded/1)

    pids = Enum.reduce(#{inspect(turns, limit: :infinity)}, pids, &GlaReplay.turn/2)

    # the trace is over: everybody may run; give them time to finish
    pids = GlaReplay.started(pids)
    for {_, p} <- pids, do: GlaReplay.resume(p)
    Process.sleep(#{wait})
    pids = GlaReplay.started(pids)

    collect = fn collect, acc ->
      receive do
        {:done, name, value} -> collect.(collect, Map.put(acc, name, {:ok, value}))
        # A normal client sends :done just before exiting. A kept client
        # stays alive after :done, so a later exit replaces its result.
        {:DOWN, _, :process, pid, reason} ->
          name = Enum.find_value(pids, fn {n, p} -> p == pid && n end)

          if name in #{inspect(scenario.keep_alive, limit: :infinity)} do
            collect.(collect, Map.put(acc, name, {:exit, reason}))
          else
            collect.(collect, Map.put_new(acc, name, {:exit, reason}))
          end
        _ -> collect.(collect, acc)
      after
        0 -> acc
      end
    end

    ended = collect.(collect, %{})
    clients = #{inspect(Keyword.keys(scenario.clients))}
    expect = #{code(expect, names)}

    for c <- clients do
      case Map.get(ended, c, :waiting) do
        :waiting -> IO.puts("\#{c}: :waiting (not finished #{wait} ms after the last turn)")
        other -> IO.puts("\#{c}: \#{inspect(other)}")
      end
    end

    # the other processes that ended
    for {name, {:exit, reason}} <- Enum.sort(ended), name != nil, name not in clients do
      IO.puts("\#{name}: {:exit, \#{inspect(reason)}}")
    end

    # the state of the servers that are alive: often that, and not what a
    # client returned, is what the property is about
    states =
      for name <- #{inspect(servers)}, p = pids[name], Process.alive?(p), into: %{} do
        state =
          try do
            {:state, :sys.get_state(p, 1000)}
          catch
            :exit, _ -> :no_answer
          end

        case state do
          {:state, value} -> IO.puts("\#{name}: state \#{inspect(value)}")
          :no_answer -> IO.puts("\#{name}: gave no state within a second")
        end

        {name, state}
      end

    # a turn of a process that did not exist: the schedule was not the trace's
    case Enum.reverse(Process.get(:gla_missing, [])) do
      [] ->
        :ok

      missing ->
        IO.puts("COULD NOT REPLAY: the trace gives a turn to \#{Enum.join(Enum.uniq(missing), ", ")}, which did not exist then")
        System.halt(3)
    end

    if expect == [] do
      IO.puts("NO VERDICT (no expectation was given)")
      System.halt(2)
    end

    same? =
      Enum.all?(expect, fn
        {c, {:state, _} = e} -> Map.get(states, c) == e
        {c, e} -> is_pid(pids[c]) and Map.get(ended, c, :waiting) == e
      end)

    IO.puts(if same?, do: "REPRODUCED", else: "NOT REPRODUCED")
    System.halt(if same?, do: 0, else: 1)
    """
  end

  @doc false
  # The first lines of every script. (With their own handler instead of
  # OTP's: that one stays behind a trap of `System.trap_signal/2`, and
  # would run if the trap failed.)
  def killed do
    ~S"""
    # A script that is killed must not end with status 0, which says REPRODUCED.
    # OTP ends in order at SIGTERM, with status 0: here the script ends at once
    # with 143, also when OTP has begun to end before this line. (Before that,
    # while Elixir starts and reads this file, a script has no say. So status 0
    # counts with a verdict in the last line only.)
    try do
      for {signal, status} <- [sigterm: 143, sigquit: 131] do
        {:ok, _} =
          System.trap_signal(signal, fn ->
            try do
              if dir = :persistent_term.get(:gla_dir, nil), do: File.rm_rf(dir)
            after
              :erlang.halt(status, flush: false)
            end
          end)
      end

      :gen_event.delete_handler(:erl_signal_server, :erl_signal_handler, [])
      :os.set_signal(:sigusr1, :default)

      ending? = fn _ ->
        [current_function: {_, at, _}, messages: messages] =
          Process.info(Process.whereis(:init), [:current_function, :messages])

        at not in [:loop, :boot_loop] or Enum.any?(messages, &match?({:stop, _}, &1))
      end

      # (init can be busy with something else for a moment)
      if Enum.all?(1..3, ending?), do: throw(:ending)
    catch
      _, _ -> :erlang.halt(143, flush: false)
    end

    """
  end

  defp var(name), do: "p_#{name}"

  # A term of the scenario as Elixir code; {:pid, name} is that process
  # (of a name the scenario does not have: a tuple like any other).
  defp code({:pid, name} = t, names) when is_atom(name),
    do: if(name in names, do: var(name), else: inspect(t, printable_limit: :infinity))

  defp code(t, names) when is_tuple(t),
    do: "{" <> (t |> Tuple.to_list() |> Enum.map_join(", ", &code(&1, names))) <> "}"

  defp code([h | t] = l, names) do
    if List.improper?(l),
      do: "[#{code(h, names)} | #{code(t, names)}]",
      else: "[" <> Enum.map_join(l, ", ", &code(&1, names)) <> "]"
  end

  defp code(%{__struct__: mod} = s, names) do
    "struct!(#{inspect(mod)}, " <> code(Map.to_list(Map.from_struct(s)), names) <> ")"
  end

  defp code(m, names) when is_map(m) and map_size(m) > 0 do
    "%{" <>
      Enum.map_join(Map.to_list(m), ", ", fn {k, v} ->
        "#{code(k, names)} => #{code(v, names)}"
      end) <> "}"
  end

  defp code(t, _names), do: inspect(t, limit: :infinity, printable_limit: :infinity)

  defp wrap(text) do
    text
    |> String.split(" ")
    |> Enum.chunk_every(12)
    |> Enum.map_join("\n#   ", &Enum.join(&1, " "))
  end
end
