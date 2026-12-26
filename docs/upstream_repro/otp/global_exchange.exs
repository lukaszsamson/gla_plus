# elixir global_exchange.exs erased
# elixir global_exchange.exs stuck
#
# Three local peers, stock OTP. A sys debug function delays selected
# messages. Failure to reach a scheduling point stops the example.
{:module, Gate, beam, _} =
  defmodule Gate do
    def install(tag, from) do
      :sys.install(:global_name_server, {:gate, &Gate.before/3, {tag, from}})
    end

    def before({tag, from} = state, {:in, {:"$gen_cast", msg}}, _) do
      pos = if tag == :init_connect, do: 2, else: 1

      if is_tuple(msg) and elem(msg, 0) == tag and elem(msg, pos) == from do
        :persistent_term.put(:held, self())

        receive do
          :continue -> :persistent_term.erase(:held)
        end

        :done
      else
        state
      end
    end

    def before(state, _, _), do: state

    # Pause the process which will send in_sync, until b and c both
    # have a session on the new connection.
    def delay_sync do
      server = :erlang.whereis(:global_name_server)
      tracer = spawn(fn -> watch() end)
      1 = :erlang.trace(server, true, [:procs, {:tracer, tracer}])
    end

    defp watch do
      receive do
        {:trace, _, :spawn, pid, {_, _, [fun | _]}} when is_function(fun) ->
          {:name, name} = :erlang.fun_info(fun, :name)

          if :lists.prefix(~c"-sync_others/1-", :erlang.atom_to_list(name)) do
            true = :erlang.suspend_process(pid)
            :persistent_term.put(:paused, self())

            receive do
              :continue -> :erlang.resume_process(pid)
            end
          else
            watch()
          end

        _ ->
          watch()
      end
    end
  end

defmodule Exchange do
  def with_peer(tag, cookie, beam, fun) do
    {:ok, peer, name} =
      :peer.start(%{
        name: ~c"#{tag}_#{System.unique_integer([:positive])}_#{System.pid()}",
        host: ~c"127.0.0.1",
        longnames: true,
        connection: :standard_io,
        env: [{~c"ERL_EPMD_ADDRESS", ~c"127.0.0.1"}],
        args:
          ~w(+S 2:2 -kernel inet_dist_use_interface {127,0,0,1} -kernel logger_level critical)c
      })

    try do
      true = :peer.call(peer, :erlang, :set_cookie, [cookie])
      {:module, Gate} = :peer.call(peer, :code, :load_binary, [Gate, ~c"gate", beam])
      fun.({peer, name})
    after
      :peer.stop(peer)
    end
  end

  defp call({p, _}, m, f, args), do: :peer.call(p, m, f, args)
  defp name({_, n}), do: n
  defp connect(p, q), do: true = call(p, :net_kernel, :connect_node, [name(q)])
  defp hold(p, tag, q), do: :ok = call(p, Gate, :install, [tag, name(q)])

  defp release(p, gate \\ :held),
    do: call(p, :erlang, :send, [call(p, :persistent_term, :get, [gate]), :continue])

  defp owner(p), do: call(p, :erlang, :spawn, [:timer, :sleep, [:infinity]])
  defp register(p, key), do: call(p, :global, :register_name, [key, owner(p)])

  defp wait(p, key, left \\ 1000)
  defp wait(p, key, 0), do: raise("did not reach #{inspect(key)} on #{name(p)}")

  defp wait(p, key, left) do
    ready =
      case key do
        {:connected, n} ->
          n in call(p, :erlang, :nodes, [])

        gate when gate in [:held, :paused] ->
          is_pid(call(p, :persistent_term, :get, [gate, nil]))

        _ ->
          state = call(p, :sys, :get_state, [:global_name_server])
          Map.has_key?(elem(state, 2), key)
      end

    unless ready do
      Process.sleep(3)
      wait(p, key, left - 1)
    end
  end

  defp pair(p, q) do
    connect(p, q)
    for n <- [p, q], do: :ok = call(n, :global, :sync, [])
  end

  def run("erased", a, b, c) do
    pair(b, c)
    pid = owner(b)
    :yes = call(b, :global, :register_name, [:b, pid])
    :yes = register(a, :a)
    hold(c, :exchange_ops, a)
    hold(b, :init_connect, a)
    connect(a, c)
    wait(c, :held)
    connect(a, b)
    wait(b, :held)
    wait(a, {:pending, name(b)})
    hold(a, :resolved, c)
    release(c)
    wait(a, :held)
    release(b)
    wait(b, name(a))
    Process.sleep(20)
    release(a)
    Process.sleep(500)

    [:undefined, ^pid, ^pid] =
      for p <- [a, b, c] do
        :ok = call(p, :global, :sync, [])
        2 = length(call(p, :erlang, :nodes, []))
        IO.inspect(call(p, :global, :whereis_name, [:b]), label: "#{name(p)} sees :b")
      end

    true = call(b, :erlang, :is_process_alive, [pid])
    :yes = IO.inspect(register(a, :b), label: "register :b again on a")
  end

  def run("stuck", a, b, c) do
    pair(a, b)
    hold(c, :resolved, a)
    connect(a, c)
    wait(c, :held)
    wait(b, {:connected, name(c)})
    Process.sleep(20)
    call(c, Gate, :delay_sync, [])
    true = call(b, :erlang, :disconnect_node, [name(c)])
    Process.sleep(80)
    release(c)
    wait(c, :paused)
    Process.sleep(300)
    connect(b, c)
    wait(b, {:pending, name(c)})
    wait(c, {:pending, name(b)})
    Process.sleep(20)
    release(c, :paused)
    Process.sleep(3000)
    true = name(b) in call(c, :erlang, :nodes, [])
    locker = elem(call(c, :sys, :get_state, [:global_name_server]), 7)

    at_lock = fn ->
      {:current_function, {:global, :lock_is_set, 5}} =
        call(c, :erlang, :process_info, [locker, :current_function])
    end

    pid = owner(c)
    at_lock.()

    try do
      reply = call(c, :global, :register_name, [:new, pid])
      raise "registration completed: #{inspect(reply)}"
    catch
      :exit, {:timeout, _} ->
        at_lock.()
        true = name(b) in call(c, :erlang, :nodes, [])
        IO.puts("register_name on c did not return in 5 s, locker still in lock_is_set/5")
    end
  end
end

[example] = System.argv()
cookie = :"c#{Base.encode16(:crypto.strong_rand_bytes(16))}"

Exchange.with_peer(:a, cookie, beam, fn a ->
  Exchange.with_peer(:b, cookie, beam, fn b ->
    Exchange.with_peer(:c, cookie, beam, fn c -> Exchange.run(example, a, b, c) end)
  end)
end)
