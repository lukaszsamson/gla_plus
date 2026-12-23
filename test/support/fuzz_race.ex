defmodule GlaPlus.Fuzz.Race do
  @moduledoc """
  Generated programs in which two or three nodes run against each other
  (`GlaPlus.Fuzz.TwoNode` has programs whose sides take turns): for the
  comparison of two ways to search the same program (the steps of a node
  apart and together, step 127), not with real nodes.

  Three processes, one or two of them on a node, and a GenServer on the
  first node that passes messages on. Each process has a few steps that
  were drawn: it sends to a pid or to a name of another node, takes a
  message (any, or the first with an even number, waiting, for a time or
  not at all), gives itself a name, starts a timer (also one of no
  time), sleeps, cuts or makes a link, watches a process or the nodes,
  makes a reference, ends itself or another process of its node. What it
  took and what it was told is its result. Messages have numbers, so an
  end of a run says who took what and in which order.
  """
  alias GlaPlus.Check

  @who [:alice, :bob, :carol]

  @places [
    [a: [:alice], b: [:bob], c: [:carol]],
    [a: [:alice], b: [:bob, :carol]],
    [a: [:alice, :carol], b: [:bob]]
  ]

  @doc """
  A program: `%{nodes:, steps: %{alice: [...], ...}}`. `flavour` says
  what can be drawn beside messages: `:plain`, `:timers`, `:cuts`,
  `:names`, `:deaths` or `:all`.
  """
  def program(flavour, len) do
    nodes = Enum.random(@places)
    place = for {n, ps} <- nodes, p <- ps, into: %{}, do: {p, n}

    {steps, _} =
      Enum.map_reduce(@who, 1, fn who, k ->
        Enum.map_reduce(1..(len - 1 + :rand.uniform(2)), k, fn _, k ->
          {step(flavour, who, place, k), k + 1}
        end)
      end)

    %{nodes: nodes, steps: Map.new(Enum.zip(@who, steps))}
  end

  defp step(flavour, who, place, k) do
    others = @who -- [who]
    far = Enum.filter(others, &(place[&1] != place[who]))
    near = others -- far
    to = Enum.random(others)
    far1 = Enum.random(far)

    plain = [
      {:send, to, k},
      {:send, far1, k},
      {:send, far1, k},
      {:relay, Enum.random(far), k},
      {:take, 0},
      {:take, 10},
      {:take, 10},
      {:even, 0},
      {:even, 10},
      {:sleep, 10},
      :ref,
      :nodes
    ]

    timers = [
      {:timer, who, 0, k},
      {:timer, who, 10, k},
      {:timer, Enum.random([who | near]), 0, k}
    ]

    cuts = [{:cut, far1}, {:cut, far1}, {:connect, far1}, :monitor_nodes, {:monitor, far1}]

    names = [
      :register,
      :register,
      :unregister,
      {:named, far1, k},
      {:named, far1, k},
      {:named, far1, k}
    ]

    deaths = [:die, {:monitor, to}, {:monitor, far1}] ++ for(n <- near, do: {:kill, n})

    Enum.random(
      case flavour do
        :plain -> plain
        :timers -> plain ++ timers ++ timers
        :cuts -> plain ++ cuts ++ cuts
        :names -> plain ++ names
        :deaths -> plain ++ deaths
        :all -> plain ++ timers ++ cuts ++ names ++ deaths
      end
    )
  end

  defp code(step) do
    case step do
      {:send, to, k} -> "(send(#{to}, {:m, #{k}}); :sent)"
      {:named, to, k} -> "(send({:gla_box, node(#{to})}, {:m, #{k}}); :sent)"
      {:relay, to, k} -> "(send(relay, {:relay, #{to}, #{k}}); :sent)"
      {:take, t} -> "take(#{t})"
      {:even, t} -> "even(#{t})"
      {:sleep, t} -> "Process.sleep(#{t})"
      :ref -> "is_reference(make_ref())"
      :nodes -> "length(Node.list())"
      {:timer, to, t, k} -> "(Process.send_after(#{to}, {:m, #{k}}, #{t}); :timer)"
      {:cut, to} -> "Node.disconnect(node(#{to}))"
      {:connect, to} -> "Node.connect(node(#{to}))"
      :monitor_nodes -> "watch_nodes()"
      {:monitor, to} -> "(Process.monitor(#{to}); :watching)"
      :register -> "named()"
      :unregister -> "unnamed()"
      :die -> "exit(:boom)"
      {:kill, to} -> "Process.exit(#{to}, :kill)"
    end
  end

  @doc "The module of a program: a function for each process, given the pids of all and of the server."
  def source(mod, program) do
    """
    defmodule #{inspect(mod)} do
    #{Enum.map_join(@who, "\n", fn who -> """
      def #{who}(alice, bob, carol, relay) do
        _ = {alice, bob, carol, relay}
        log = []
      #{Enum.map_join(program.steps[who], "\n", &"    log = [#{code(&1)} | log]")}
        last = take(100)
        Enum.reverse([last | log])
      end
      """ end)}
      def take(time) do
        receive do
          {:m, k} -> k
          {:DOWN, _, _, _, why} -> {:down, why}
          {what, n} when what in [:nodeup, :nodedown] -> {what, n}
        after
          time -> :none
        end
      end

      def even(time) do
        receive do
          {:m, k} when rem(k, 2) == 0 -> k
        after
          time -> :none
        end
      end

      def named do
        Process.register(self(), :gla_box)
      rescue
        _ -> :taken
      end

      def unnamed do
        Process.unregister(:gla_box)
      rescue
        _ -> :no_name
      end

      def watch_nodes do
        if Process.get(:watching), do: :again, else: watch_first()
      end

      defp watch_first do
        Process.put(:watching, true)
        :net_kernel.monitor_nodes(true)
      end
    end

    defmodule #{inspect(mod)}.Relay do
      use GenServer
      def init(_), do: {:ok, 0}

      def handle_info({:relay, to, k}, n) do
        send(to, {:m, k})
        {:noreply, n + 1}
      end

      def handle_info(_, n), do: {:noreply, n}
    end
    """
  end

  @doc "The scenario of a program whose module is in `file`."
  def scenario(name, mod, file, program, opts \\ %{}) do
    [{first, ps} | rest] = program.nodes
    args = for p <- [:alice, :bob, :carol, :relay], do: {:pid, p}

    Map.merge(
      %{
        name: name,
        files: [file],
        servers: [relay: {Module.concat(mod, Relay), 0}],
        nodes: [{first, [:relay | ps]} | rest],
        clients: for(p <- @who, do: {p, {mod, p, args}}),
        keep_alive: @who,
        checks: [:one_outcome],
        skip_generic: ["NoCrash"],
        clock: :quiet,
        bounds: %{max_int: 1_000, max_mailbox: 8, max_timer_fires: 8},
        timeout: 90,
        # A crash and a bound can race to be reported first.
        workers: 1
      },
      opts
    )
  end

  @doc """
  A race with a loop. The sender waits for a death, then either finishes
  or starts a loop while a message that can crash the reader is on its way.
  The reader skips the odd messages. A cut can lose the even one.
  """
  def loop(mod, kind) do
    [sender, target, reader] = shuffle(@who)
    even = 2 * Enum.random(1..3)
    skipped = Enum.random([1, 2])
    noise = for i <- 1..skipped, do: "send(reader, {:m, #{2 * i - 1}})"

    body =
      case kind do
        :dead -> "send(dead, :noise)"
        :sleep -> "Process.sleep(0)"
        :poll -> "receive do :never -> :ok after 0 -> :ok end"
        :bound -> "send({:missing, node(dead)}, :noise)"
        :cut -> "send(dead, :noise)"
      end

    source = """
    defmodule #{inspect(mod)} do
      def send_after_down(dead, reader) do
        ref = Process.monitor(dead)
        receive do
          {:DOWN, ^ref, :process, ^dead, _} -> :ok
        end
        #{Enum.join(noise, "\n    ")}
        case GlaPlus.Model.choose([:finish, :loop]) do
          :finish ->
            send(reader, {:m, #{even}})
            #{if kind == :cut, do: "Node.disconnect(node(reader))", else: ":done"}
          :loop ->
            send(reader, {:m, #{even + 2}})
            spin(dead)
        end
      end

      defp spin(dead) do
        #{body}
        spin(dead)
      end

      def end_now, do: :done

      def read do
        receive do
          {:m, i} when rem(i, 2) == 0 ->
            #{if kind == :cut, do: "i", else: "if i == #{even}, do: i, else: exit(:boom)"}
        #{if kind == :cut, do: "after 0 -> :empty"}
        end
      end

      def delivered(view), do: view.result.#{reader} == {:ok, #{even}}
    end
    """

    opts = %{
      nodes: [a: [sender], b: [target], c: [reader]],
      clients: [
        {sender, {mod, :send_after_down, [{:pid, target}, {:pid, reader}]}},
        {target, {mod, :end_now, []}},
        {reader, {mod, :read, []}}
      ],
      # (a sleep or a poll of no time goes round only under the quiet clock)
      clock: if(kind in [:sleep, :poll], do: :quiet, else: Enum.random([false, :quiet])),
      bounds: %{max_mailbox: 4},
      checks: [:one_outcome],
      cover_finally: if(kind == :cut, do: [{mod, :delivered}], else: [])
    }

    {source, opts}
  end

  ## Programs that go round

  @doc """
  A program with recursion, for the comparison of the steps of a node
  apart and together: `%{nodes:, clock:, one_outcome:, cover:, procs:
  %{alice: %{pre: [stmt], core: core}, ...}}`, drawn with `:rand` (seed
  it first). `len` is the most statements a process has before its core.

  The grammar:

      stmt  = {:send, to, k} | {:named, far, k} | :register | {:take, t}
            | {:sleep, t} | {:monitor, to} | {:link, to} | {:unlink, to}
            | {:relink, to} | :trap | {:cut, far} | {:connect, far}
            | {:kill, near}
      core  = :return | :crash
            | {:victim, bad, t}                 # crashes on {:m, bad}, else returns
            | {:after_down, who, sends, tail}   # waits for who's end, sends, tail
            | tail
      tail  = :done | {:loop, body, bound} | {:poll, bound}
            | {:choose, tail}  # (after a wait) end at once, or send and go round
      body  = {:dead, to}        # a send to a pid (gone when `to` has ended)
            | {:far_name, to}    # a send to a name of to's node that nobody has
            | :near_name         # a send to a name of its own node that nobody has
            | :sleep0 | :after0  # Process.sleep(0), receive after 0
            | :selective0        # a selective receive that times out at once
      bound = :forever | 1..3

  `shape` says what is drawn. `{:starve, :dead}` and `{:starve, :sleep0}`
  are the program in which a row of steps that goes first for ever
  changes the verdict, with one of the two loop bodies that did so in
  the kernel as it was (`old_kernels/0`): the looper is alone on its
  node, the first message it sends is the one the victim crashes on,
  nothing else is sent to the victim, and the check stops for nothing
  but the crash. The rest (who and where, the statements before, what is
  sent behind, whether the looper may also end, the clock) is drawn.
  `grown/5` makes a fixed share of its programs that way (`shape/1`), so
  that finding such a fault does not hang on the seed.

  `:any` draws everything. Six of seven programs are staged: a looper
  waits for the end of an ender, sends a victim a message that may crash
  it, and goes round; the verdict then depends on whether that message
  is delivered while the looper goes round, which is what a row of steps
  that go first for ever could keep from happening. The others draw each core freely.

  Two things keep the first counterexample of a check from depending on
  the order of the search rather than on what the runs can do: a victim
  waits with a timeout (a wait for ever would be a Deadlock beside the
  crash, and which of the two a search meets first is its own order),
  and the scenario has one worker (with more, which of a crash and the
  mailbox bound a search meets first can change from one check to the
  next of the same scenario).
  """
  def grow(len, shape \\ :any)

  def grow(len, {:starve, body}) do
    nodes = Enum.random(@places)
    looper = Enum.random(for {_n, [p]} <- nodes, do: p)
    [ender, victim] = shuffle(@who -- [looper])
    [bad | more] = Enum.take(shuffle([2, 4, 6]), :rand.uniform(2))
    sends = for k <- [bad | more], do: {victim, k}
    sends = if :rand.uniform(4) == 1, do: sends ++ [{ender, 8}], else: sends
    loop = {:loop, if(body == :dead, do: {:dead, ender}, else: body), :forever}

    cores = %{
      looper => {:after_down, ender, sends, maybe(loop)},
      ender => :return,
      victim => {:victim, bad, 50}
    }

    # (nothing that the victim could take before the message, that would
    # let time pass, or that makes the steps of the nodes apart again)
    {procs, _} =
      Enum.map_reduce(@who, 11, fn who, k ->
        n = :rand.uniform(if(who == looper, do: min(len, 1), else: len) + 1) - 1

        pre =
          for i <- 1..n//1 do
            Enum.random(
              [:register, :trap, {:sleep, 0}, {:take, 0}, {:monitor, Enum.random(@who -- [who])}] ++
                if(who == ender, do: [{:send, looper, k + i}], else: [])
            )
          end

        {{who, %{pre: pre, core: cores[who]}}, k + n}
      end)

    %{
      nodes: nodes,
      staged: true,
      # (a sleep of no time goes round without being counted only there)
      clock: if(body == :sleep0, do: :quiet, else: Enum.random([:quiet, false])),
      one_outcome: false,
      cover: :rand.uniform(3) == 1,
      procs: Map.new(procs)
    }
  end

  def grow(len, :any) do
    nodes = Enum.random(@places)
    place = for {n, ps} <- nodes, p <- ps, into: %{}, do: {p, n}
    alone = for {_n, [p]} <- nodes, do: p
    staged = :rand.uniform(7) > 1

    cores =
      if staged do
        looper = if :rand.uniform(5) > 1, do: Enum.random(alone), else: Enum.random(@who)
        [ender, victim] = shuffle(@who -- [looper])
        sent = Enum.take(shuffle([2, 4, 6]), :rand.uniform(2))
        sends = for k <- sent, do: {victim, k}
        sends = if :rand.uniform(4) == 1, do: sends ++ [{ender, 8}], else: sends
        # (the victim takes one message: most often it crashes on the first)
        bad = Enum.random(List.duplicate(hd(sent), 5) ++ [List.last(sent), 10])

        %{
          looper => {:after_down, ender, sends, maybe(tail(looper, ender, place, true))},
          ender => if(:rand.uniform(7) == 1, do: :crash, else: :return),
          victim => {:victim, bad, Enum.random([50, 50, 50, 10, 0])}
        }
      else
        Map.new(@who, fn who ->
          other = Enum.random(@who -- [who])

          core =
            Enum.random([
              :return,
              {:victim, Enum.random([2, 4]), Enum.random([50, 10, 0])},
              tail(who, other, place, false),
              {:after_down, other, [{Enum.random(@who -- [who]), Enum.random([2, 4])}],
               tail(who, other, place, false)}
            ])

          {who, core}
        end)
      end

    {procs, _} =
      Enum.map_reduce(@who, 11, fn who, k ->
        # (the looper of a staged program has at most one: a link or a
        # cut there most often makes the steps of the nodes apart again)
        most =
          if staged and match?({:after_down, _, _, _}, cores[who]), do: min(len, 1), else: len

        n = :rand.uniform(most + 1) - 1
        pre = for i <- 1..n//1, do: stmt(who, place, k + i, staged)
        {{who, %{pre: pre, core: cores[who]}}, k + n}
      end)

    %{
      nodes: nodes,
      staged: staged,
      clock: Enum.random([:quiet, :quiet, false]),
      one_outcome: :rand.uniform(3) == 1,
      cover: :rand.uniform(3) == 1,
      procs: Map.new(procs)
    }
  end

  # Enum.shuffle and Enum.take_random changed their draws in Elixir 1.21.
  # Keep one draw per item for these lists of two or three elements.
  defp shuffle(items), do: Enum.sort_by(items, fn _ -> :rand.uniform() end)

  # Most often a looper that goes round for ever chooses between that and
  # ending: without a run that ends the check has no verdict to compare
  # ("vacuous") but for a crash.
  defp maybe(:done), do: :done

  defp maybe(tail) do
    share = if elem(tail, tuple_size(tail) - 1) == :forever, do: 5, else: 3
    if :rand.uniform(6) <= share, do: {:choose, tail}, else: tail
  end

  defp tail(who, dead, place, staged) do
    far = Enum.filter(@who -- [who], &(place[&1] != place[who]))
    far1 = if far == [], do: dead, else: Enum.random(far)

    bodies = [
      {:dead, dead},
      {:dead, dead},
      {:dead, dead},
      {:far_name, if(place[dead] != place[who], do: dead, else: far1)},
      :near_name,
      :sleep0,
      :sleep0,
      :after0,
      :after0,
      :selective0
    ]

    # (a row that goes round for ever is what could starve the others)
    bound = if :rand.uniform(5) > 1, do: :forever, else: :rand.uniform(3)
    body = Enum.random(bodies)
    # (sends to a name for ever end at the bound of the mailbox)
    few = if :rand.uniform(4) > 1, do: :rand.uniform(3), else: bound

    case :rand.uniform(if(staged, do: 12, else: 8)) do
      1 -> :done
      2 -> {:poll, bound}
      _ -> {:loop, body, if(match?({:far_name, _}, body), do: few, else: bound)}
    end
  end

  # (in a staged program no process kills another: a crash that does not
  # depend on the message on its way would hide the one that does)
  defp stmt(who, place, k, staged) do
    others = @who -- [who]
    far = Enum.filter(others, &(place[&1] != place[who]))
    near = others -- far
    to = Enum.random(others)
    far1 = if far == [], do: to, else: Enum.random(far)

    Enum.random(
      [
        {:send, to, k},
        {:send, far1, k},
        {:named, far1, k},
        :register,
        {:take, 0},
        {:take, 10},
        {:sleep, 0},
        {:sleep, 10},
        {:monitor, to},
        {:monitor, far1},
        {:link, to},
        {:unlink, to},
        {:relink, far1},
        :trap,
        {:cut, far1},
        {:cut, far1},
        {:connect, far1}
      ] ++ if(staged, do: [], else: for(n <- near, do: {:kill, n}))
    )
  end

  defp stmt_code(stmt) do
    case stmt do
      {:send, to, k} -> "(send(#{to}, {:m, #{k}}); :sent)"
      {:named, to, k} -> "(send({:gla_box, node(#{to})}, {:m, #{k}}); :sent)"
      :register -> "named()"
      {:take, t} -> "take(#{t})"
      {:sleep, t} -> "Process.sleep(#{t})"
      {:monitor, to} -> "(Process.monitor(#{to}); :watching)"
      {:link, to} -> "(Process.link(#{to}); :linked)"
      {:unlink, to} -> "(Process.unlink(#{to}); :unlinked)"
      {:relink, to} -> "relink(#{to})"
      :trap -> "Process.flag(:trap_exit, true)"
      {:cut, to} -> "Node.disconnect(node(#{to}))"
      {:connect, to} -> "Node.connect(node(#{to}))"
      {:kill, to} -> "Process.exit(#{to}, :kill)"
    end
  end

  defp core_code(who, core) do
    case core do
      :return ->
        ":done"

      :crash ->
        "exit(:boom)"

      {:victim, bad, :infinity} ->
        "receive do\n      {:m, #{bad}} -> exit(:boom)\n      {:m, k} -> k\n    end"

      {:victim, bad, t} ->
        "receive do\n      {:m, #{bad}} -> exit(:boom)\n      {:m, k} -> k\n    after\n      #{t} -> :none\n    end"

      # (choosing: the messages are sent only by the looper that goes
      # round; the one that ends sends a harmless one)
      {:after_down, dead, [{to, _} | _] = sends, {:choose, tail}} ->
        go = for({to, k} <- sends, do: "send(#{to}, {:m, #{k}})") ++ [tail_code(who, tail)]

        "await_down(#{dead})\n    case GlaPlus.Model.choose([:finish, :go]) do\n" <>
          "      :finish ->\n        send(#{to}, {:m, 1})\n        :done\n" <>
          "      :go ->\n        #{Enum.join(go, "\n        ")}\n    end"

      {:after_down, dead, sends, tail} ->
        Enum.join(
          ["await_down(#{dead})"] ++
            for({to, k} <- sends, do: "send(#{to}, {:m, #{k}})") ++ [tail_code(who, tail)],
          "\n    "
        )

      tail ->
        tail_code(who, tail)
    end
  end

  defp tail_code(_who, :done), do: ":done"
  defp tail_code(_who, {:poll, bound}), do: "poll(#{inspect(bound)})"
  defp tail_code(who, {:loop, _, bound}), do: "#{who}_loop(#{inspect(bound)}, alice, bob, carol)"

  defp body_code(body) do
    case body do
      {:dead, to} -> "send(#{to}, :noise)"
      {:far_name, to} -> "send({:nobody, node(#{to})}, :noise)"
      :near_name -> "nobody()"
      :sleep0 -> "Process.sleep(0)"
      :after0 -> "receive do\n    after\n      0 -> :ok\n    end"
      :selective0 -> "receive do\n      {:m, 999} -> :ok\n    after\n      0 -> :ok\n    end"
    end
  end

  defp loop_of(%{core: {:after_down, _, _, {:loop, body, _}}}), do: body
  defp loop_of(%{core: {:after_down, _, _, {:choose, {:loop, body, _}}}}), do: body
  defp loop_of(%{core: {:loop, body, _}}), do: body
  defp loop_of(_), do: nil

  @doc "The module of a grown program: a function for each process, given the pids of all three."
  def grown_source(mod, program) do
    procs =
      Enum.map_join(@who, "\n", fn who ->
        proc = program.procs[who]

        loop =
          case loop_of(proc) do
            nil ->
              ""

            body ->
              """

                defp #{who}_loop(0, _alice, _bob, _carol), do: :looped

                defp #{who}_loop(n, alice, bob, carol) do
                  _ = {alice, bob, carol}
                  #{body_code(body)}
                  #{who}_loop(dec(n), alice, bob, carol)
                end
              """
          end

        """
          def #{who}(alice, bob, carol) do
            _ = {alice, bob, carol}
            log = []
        #{Enum.map_join(proc.pre, "\n", &"    log = [#{stmt_code(&1)} | log]")}
            last = (
            #{core_code(who, proc.core)}
            )
            Enum.reverse([last | log])
          end
        #{loop}
        """
      end)

    watched = Enum.find(@who, &match?(%{core: {:victim, _, _}}, program.procs[&1])) || :alice

    """
    defmodule #{inspect(mod)} do
    #{procs}
      def dec(:forever), do: :forever
      def dec(n), do: n - 1

      def await_down(pid) do
        ref = Process.monitor(pid)

        receive do
          {:DOWN, ^ref, _, _, _} -> :ok
        end
      end

      def poll(n) do
        receive do
          {:m, k} -> k
        after
          0 -> if n == 1, do: :none, else: poll(dec(n))
        end
      end

      def take(time) do
        receive do
          {:m, k} -> k
          {:DOWN, _, _, _, why} -> {:down, why}
          {:EXIT, _, why} -> {:exit, why}
        after
          time -> :none
        end
      end

      def relink(pid) do
        Process.link(pid)
        Process.unlink(pid)
        Process.link(pid)
        :relinked
      end

      def named do
        Process.register(self(), :gla_box)
      rescue
        _ -> :taken
      end

      def nobody do
        send(:nobody, :noise)
      rescue
        _ -> :none
      end

      def took(view), do: match?({:ok, _}, view.result.#{watched})
    end
    """
  end

  @doc "The scenario of a grown program whose module is in `file`."
  def grown_scenario(name, mod, file, program) do
    args = for p <- @who, do: {:pid, p}

    GlaPlus.Scenario.new(%{
      name: name,
      files: [file],
      nodes: program.nodes,
      clients: for(p <- @who, do: {p, {mod, p, args}}),
      checks: if(program.one_outcome, do: [:one_outcome], else: []),
      cover_finally: if(program.cover, do: [{mod, :took}], else: []),
      clock: program.clock,
      bounds: %{max_int: 1_000, max_mailbox: 4, max_timer_fires: 8},
      timeout: 90,
      workers: 1
    })
  end

  @doc """
  Runs a scenario with the steps of a node apart (`:forced_apart`,
  whatever `GLA_NODE_STEPS` says) and together (with `GLA_NODE_STEPS`
  unset for the run): `{apart, together, reduced}`, where `reduced` says
  that the together side was taken with the steps together to its end
  (`:together`), without the far steps (`:near`, `stats.node_steps_far`),
  or that it fell back to the steps apart (`:apart`, which proves
  nothing).
  """
  def run_both(%GlaPlus.Scenario{} = s) do
    apart = Check.run(%{s | name: s.name <> "_apart", node_steps: :forced_apart})
    s = %{s | node_steps: :together}
    before = System.get_env("GLA_NODE_STEPS")
    System.delete_env("GLA_NODE_STEPS")

    try do
      together = Check.run(s)

      reduced =
        cond do
          not GlaPlus.Scenario.node_steps?(s) -> :apart
          together.stats[:node_steps_first] -> :apart
          together.stats[:node_steps_far] -> :near
          true -> :together
        end

      {apart, together, reduced}
    after
      if before, do: System.put_env("GLA_NODE_STEPS", before)
    end
  end

  @doc """
  The two results compared on the kind of result, the property, whether
  the search was exhaustive, the set of ends of runs, the cover (an entry
  that one side reports `:not_known` matches anything) and the limits
  reached. Returns `:same` or `{:differ, what}`. Two checks that
  stopped before a verdict (at a bound, at the time limit) are `:same`
  too and show nothing: count them apart (`tally/1`).
  """
  def compare(apart, together) do
    view = fn r ->
      %{
        kind: r.kind,
        property: r.property,
        exhaustive: r.exhaustive,
        ends: r.terminals && Enum.sort(Enum.uniq(r.terminals)),
        cover: r.cover,
        limits: r.limits
      }
    end

    {a, t} = {view.(apart), view.(together)}

    # (an entry of cover that one side does not know, because its search
    # stopped at a counterexample or a limit, says nothing either way)
    known = fn mine, theirs ->
      for {m, o} <- Enum.zip(mine, theirs),
          do: if(:not_known in [m.status, o.status], do: %{m | status: :not_known}, else: m)
    end

    {a, t} =
      if length(a.cover) == length(t.cover),
        do: {%{a | cover: known.(a.cover, t.cover)}, %{t | cover: known.(t.cover, a.cover)}},
        else: {a, t}

    if a == t do
      :same
    else
      {:differ,
       for(k <- Map.keys(a), a[k] != t[k], into: %{}, do: {k, {:apart, a[k], :together, t[k]}})}
    end
  end

  @doc """
  What `n` comparisons are worth. `results` are maps with `:apart`,
  `:together` and `:reduced` (`run_both/1`), as `grown/5` returns them:

    * `reduced`: the together side was taken with the steps together;
    * `conclusive`: both sides have a verdict (neither is inconclusive);
    * `both`: the two at once. Only these compare the reduction with the
      steps apart;
    * `stopped`: reduced, and the together side is inconclusive.
  """
  def tally(results) do
    reduced? = &(&1.reduced != :apart)
    conclusive? = &(&1.apart.kind != :inconclusive and &1.together.kind != :inconclusive)

    %{
      n: length(results),
      reduced: Enum.count(results, reduced?),
      conclusive: Enum.count(results, conclusive?),
      both: Enum.count(results, &(reduced?.(&1) and conclusive?.(&1))),
      stopped: Enum.count(results, &(reduced?.(&1) and &1.together.kind == :inconclusive))
    }
  end

  @doc "What `grow/2` draws for program `k` of a seed: a quarter each starves by one of the two bodies."
  def shape(k) do
    case rem(k, 4) do
      1 -> {:starve, :sleep0}
      2 -> {:starve, :dead}
      _ -> :any
    end
  end

  @doc """
  The comparison of `n` grown programs of `seed` (each of at most `len`
  statements before its core), written to `dir`: a map for each, with
  `:program`, `:source`, `:verdict` (as `compare/2`), `:reduced` (as
  `run_both/1`) and the two results. `tag` goes into the module names, so
  that a run with another kernel compiles its own.
  """
  def grown(seed, n, len, dir, tag \\ ""),
    do: for(k <- 1..n, do: grown_one(seed, k, len, dir, tag))

  @doc "Program `k` of `grown/5`."
  def grown_one(seed, k, len, dir, tag \\ "") do
    :rand.seed(:exsss, {seed, 1_000 + k, :erlang.phash2({seed, k, 133})})
    program = grow(len, shape(k))
    mod = Module.concat(Fix, "Grown#{tag}#{seed}x#{k}")
    file = Path.join(dir, "grown_#{tag}#{seed}_#{k}.ex")
    source = grown_source(mod, program)
    File.write!(file, source)
    s = grown_scenario("grown_#{tag}#{seed}_#{k}", mod, file, program)
    {apart, together, reduced} = run_both(s)

    %{
      k: k,
      seed: seed,
      program: program,
      source: source,
      file: file,
      apart: apart,
      together: together,
      reduced: reduced,
      verdict: compare(apart, together)
    }
  end

  @doc """
  The name of a directory of this test run's own in the system's
  temporary directory. (With the VM's process id: two VMs count their
  unique integers from the same start.)
  """
  def tmp_dir(name) do
    Path.join(
      System.tmp_dir!(),
      "#{name}_#{System.pid()}_#{System.unique_integer([:positive])}"
    )
  end

  @doc """
  The check with a copy of the kernel in which `fixed` (once in it) is
  `old` again (test/step131_kernel_review_test.exs): `fun` runs with
  `GLA_PRIV` set to the copy.
  """
  def with_kernel({old, fixed}, fun) do
    dir = tmp_dir("gla_kernel")
    File.mkdir_p!(dir)
    priv = GlaPlus.RunDir.priv()

    # (one by one: the directory itself is a link in a build)
    for entry <- File.ls!(priv), do: File.cp_r!(Path.join(priv, entry), Path.join(dir, entry))

    file = Path.join(dir, "tla/GlaKernel.tla")
    text = File.read!(file)

    unless length(String.split(text, fixed)) == 2,
      do: raise("not once in the kernel: #{fixed}")

    File.write!(file, String.replace(text, fixed, old))
    before = System.get_env("GLA_PRIV")
    System.put_env("GLA_PRIV", dir)

    try do
      fun.()
    after
      if before, do: System.put_env("GLA_PRIV", before), else: System.delete_env("GLA_PRIV")
      File.rm_rf!(dir)
    end
  end

  @doc """
  The two fixes of step 131 (`{as it was, as it is}` in GlaKernel.tla):
  a send to a gone pid of another node, and a sleep of no time under
  `clock: :quiet`, not counted as steps that can go round.
  """
  def old_kernels do
    [
      dead_send:
        {"THEN (IF GlaRound(gla_s.o) THEN 5 ELSE 4)",
         "THEN (IF GlaRound(gla_s.o) \\/ ~WaitMail(p, gla_s.o) THEN 5 ELSE 4)"},
      no_time:
        {"IF GlaWakes(p) THEN (IF GlaClock THEN 1 ELSE 2)",
         "IF GlaWakes(p) THEN (IF GlaClock /\\ frame[p].wait.after.i > 0 THEN 1 ELSE 2)"}
    ]
  end

  @doc "Runs the program with the steps apart (forced) and together: the two results."
  def both(name, mod, file, program, opts \\ %{}) do
    s = GlaPlus.Scenario.new(scenario(name, mod, file, program, opts))
    {apart, together, _reduced} = run_both(s)
    {apart, together}
  end

  @doc "As `both/5`, with how the together side was taken (`run_both/1`)."
  def both_reduced(name, mod, file, program, opts \\ %{}) do
    run_both(GlaPlus.Scenario.new(scenario(name, mod, file, program, opts)))
  end
end
