# The connection of two nodes goes when both name servers of :global have
# applied the names of an exchange, and their lockers have still to delete
# their locks. Who connects them again, and what is left of the name?
# (docs/STEP41.md, step 217)
#
# Needs OTP 27-29 and Elixir only. Two peers, driven over their standard input.
# Command:  elixir applied_then_cut.exs [RUNS]      (default 10)
#
# "held": both servers wait in front of the nodedown. The lockers are
# suspended from the last message of the exchange on. OTP's code is not changed.
#
# Expected of each run: `:n` was the winner's on both nodes; after the cut the
# DOWN of the lost connection has taken it away on the loser's node, before the
# nodedown is handled; the nodes are not connected while the lockers are
# suspended; and in some runs they are when the lockers go on, with both
# servers held. A locker deletes its locks with a call to one node after the
# other, and the call to the other node connects. If its own server is the
# first, which is held here, it does not get that far: `:nobody`.

{:module, _, agent, _} =
  defmodule Probe.Applied do
    # Only a process that suspended the locker can resume it.
    def start do
      me = self()

      pid =
        :erlang.spawn(fn ->
          state = :sys.get_state(:global_name_server)
          [locker | _] = :lists.filter(&:erlang.is_pid/1, :erlang.tuple_to_list(state))
          :erlang.register(:probe, self())
          :ok = :sys.install(:global_name_server, {:probe, &__MODULE__.hook/3, nil})
          :erlang.send(me, :ready)
          serve(locker, false)
        end)

      receive do
        :ready -> pid
      end
    end

    defp serve(locker, held) do
      receive do
        {:suspend, from} ->
          :erlang.suspend_process(locker, [:unless_suspending])
          :erlang.send(from, :suspended)
          serve(locker, held)

        :held ->
          serve(locker, true)

        :resume ->
          :erlang.resume_process(locker)
          serve(locker, held)

        {:held?, from} ->
          :erlang.send(from, {:held, held})
          serve(locker, held)
      end
    end

    def held? do
      :erlang.send(:probe, {:held?, self()})

      receive do
        {:held, held} -> held
      end
    end

    def resume, do: :erlang.send(:probe, :resume)

    def hook(st, {:in, {:"$gen_cast", msg}}, _)
        when :erlang.element(1, msg) in [:exchange_ops, :resolved] do
      :erlang.send(:probe, {:suspend, self()})

      receive do
        :suspended -> st
      end
    end

    def hook(st, {:in, msg}, _) when :erlang.element(1, msg) == :nodedown do
      :erlang.send(:probe, :held)

      receive do
        :probe_go -> st
      end
    end

    def hook(st, _, _), do: st

    def register do
      me = self()

      :erlang.spawn(fn ->
        :erlang.send(me, {:registered, :global.register_name(:n, self())})
        :timer.sleep(:infinity)
      end)

      receive do
        {:registered, r} -> r
      end
    end

    # (Elixir is not on the peers' path; the table without the server, which
    # can be held)
    def names do
      name = fn {n, pid, _, _} -> {n, :erlang.node(pid)} end
      :lists.map(name, :ets.tab2list(:global_names))
    end

    def exchanged?(other), do: names() != [] and known?(other)

    defp known?(other) do
      known = :erlang.element(3, :sys.get_state(:global_name_server))
      :erlang.is_map_key(other, known)
    end
  end

wait = fn wait, what, f, n ->
  cond do
    f.() -> true
    n == 0 -> what && raise("not seen: #{what}")
    true -> Process.sleep(10) && wait.(wait, what, f, n - 1)
  end
end

run = fn who ->
  tag = "#{System.pid()}x#{System.unique_integer([:positive])}"
  cookie = ~c"c#{:rand.uniform(1_000_000_000)}"

  [a, c] =
    for n <- ["a", "c"] do
      opts = %{
        name: :"#{n}#{tag}",
        host: ~c"127.0.0.1",
        longnames: true,
        connection: :standard_io,
        args: [~c"-setcookie", cookie]
      }

      {:ok, peer, node} = :peer.start(opts)
      {:module, _} = :peer.call(peer, :code, :load_binary, [Probe.Applied, ~c"probe", agent])
      :peer.call(peer, Probe.Applied, :start, [])
      :yes = :peer.call(peer, Probe.Applied, :register, [])
      {peer, node}
    end

  on = fn {peer, _}, f, args -> :peer.call(peer, Probe.Applied, f, args) end
  up = fn {peer, _} -> :peer.call(peer, :erlang, :nodes, []) != [] end
  true = :peer.call(elem(a, 0), :net_kernel, :connect_node, [elem(c, 1)])

  wait.(
    wait,
    "the exchange",
    fn ->
      on.(a, :exchanged?, [elem(c, 1)]) and on.(c, :exchanged?, [elem(a, 1)])
    end,
    1000
  )

  short = fn names ->
    for {n, node} <- names, do: {n, if(node == elem(a, 1), do: :a, else: :c)}
  end

  before = {short.(on.(a, :names, [])), short.(on.(c, :names, []))}
  true = :peer.call(elem(a, 0), :erlang, :disconnect_node, [elem(c, 1)])
  wait.(wait, "both held", fn -> on.(a, :held?, []) and on.(c, :held?, []) end, 500)
  left = {short.(on.(a, :names, [])), short.(on.(c, :names, []))}
  Process.sleep(500)
  suspended = up.(a) or up.(c)

  goes_on = fn node ->
    on.(node, :resume, [])
    wait.(wait, nil, fn -> up.(a) and up.(c) end, 100) == true
  end

  {first, second} = if who == :a, do: {a, c}, else: {c, a}
  by = if goes_on.(first), do: :first, else: if(goes_on.(second), do: :second, else: :nobody)
  for {peer, _} <- [a, c], do: :peer.stop(peer)

  {:before, before, :left, left, :connected_while_suspended, suspended, :goes_on, who,
   :connected_by, by}
end

runs = String.to_integer(List.first(System.argv()) || "10")

IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")

for(who <- [:a, :c], _ <- 1..runs, do: run.(who))
|> Enum.frequencies()
|> Enum.each(&IO.inspect(&1, width: 160))
