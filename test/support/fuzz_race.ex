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
        workers: 4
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
    [sender, target, reader] = Enum.shuffle(@who)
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
            #{if kind in [:bound, :cut], do: "i", else: "if i == #{even}, do: i, else: exit(:boom)"}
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
      clock: if(kind == :sleep, do: :quiet, else: Enum.random([false, :quiet])),
      bounds: %{max_mailbox: 4},
      checks: [:one_outcome],
      cover_finally: if(kind == :cut, do: [{mod, :delivered}], else: [])
    }

    {source, opts}
  end

  @doc "Runs the program with the steps apart and together: the two results."
  def both(name, mod, file, program, opts \\ %{}) do
    s = scenario(name, mod, file, program, opts)
    {Check.run(s), Check.run(Map.put(s, :node_steps, :together))}
  end
end
