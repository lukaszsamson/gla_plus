# try around code with effects.
defmodule Fix.TryFx do
  # a call to a server that stops without answering
  def call_stopping(srv) do
    try do
      GenServer.call(srv, :stop_now)
    catch
      :exit, _ -> :caught
    end
  end

  # a call to a server that is gone already
  def call_gone(srv) do
    ref = Process.monitor(srv)
    GenServer.cast(srv, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    try do
      GenServer.call(srv, :n)
    catch
      :exit, _ -> :caught
    end
  end

  # the same, and the handler does not take exits: the process ends
  def call_gone_uncaught(srv) do
    ref = Process.monitor(srv)
    GenServer.cast(srv, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    try do
      GenServer.call(srv, :n)
    catch
      :throw, _ -> :caught
    end
  end

  # send to a name nobody has
  def send_nobody do
    try do
      send(:tryfx_nobody, :hello)
      :sent
    rescue
      ArgumentError -> :badarg
    end
  end

  # a throw after a receive and a send
  def receive_throw(peer) do
    try do
      send(peer, {:ask, self()})

      receive do
        {:answer, x} -> throw({:got, x})
      end
    catch
      {:got, x} -> {:caught, x}
    end
  end

  def answerer(x) do
    receive do
      {:ask, from} -> send(from, {:answer, x})
    end

    :answered
  end

  # after: runs on both ways out, and its sends are in order
  def with_after(peer, fail?) do
    try do
      send(peer, {:note, 1})
      if fail?, do: throw(:failed)
      send(peer, {:note, 2})
      :fine
    catch
      :failed -> :failed
    after
      send(peer, {:note, :after})
    end
  end

  def notes(n, acc) when n == 0, do: Enum.reverse(acc)

  def notes(n, acc) do
    receive do
      {:note, x} -> notes(n - 1, [x | acc])
    end
  end

  # the inner handler does not match: the outer one takes it
  def nested(srv) do
    try do
      try do
        GenServer.call(srv, :n)
        send(:tryfx_nobody, :hello)
        :sent
      catch
        :throw, _ -> :inner
      end
    rescue
      ArgumentError -> :outer
    end
  end

  # a loop that tries each server and notes which ones answered
  def ask_each([], acc), do: Enum.reverse(acc)

  def ask_each([srv | rest], acc) do
    r =
      try do
        GenServer.call(srv, :n)
      catch
        :exit, _ -> :down
      end

    ask_each(rest, [r | acc])
  end

  def stop_then_ask(servers, victim) do
    ref = Process.monitor(victim)
    GenServer.cast(victim, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    ask_each(servers, [])
  end

  # an error raised by ordinary code after an effect in the protected part
  def raise_after_send(peer) do
    try do
      send(peer, {:note, 1})
      :erlang.error(:boom)
    rescue
      e in ErlangError -> {:rescued, e.original}
    end
  end

  # a loop with effects whose closure raises midway
  def each_until(peer, items) do
    try do
      Enum.each(items, fn x ->
        if x == :stop, do: throw(:stopped)
        send(peer, {:note, x})
      end)

      :all
    catch
      :stopped -> :stopped
    end
  end

  # exit/1 in the protected part, caught as an exit
  def exit_inside(peer) do
    try do
      send(peer, {:note, 1})
      exit(:leaving)
    catch
      :exit, reason -> {:exit, reason}
    end
  end

  # link to a process that is gone
  def link_gone(srv) do
    ref = Process.monitor(srv)
    GenServer.cast(srv, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    try do
      Process.link(srv)
      :linked
    rescue
      _ -> :noproc
    catch
      :exit, _ -> :exit
    end
  end

  # the recursive call is inside the try: every level keeps its handler
  def deep(0), do: :done

  def deep(n) do
    try do
      send(self(), n)
      deep(n - 1)
    catch
      _, _ -> :caught
    end
  end
end

defmodule Fix.TryFx.Srv do
  use GenServer
  def init(n), do: {:ok, n}
  def handle_call(:n, _from, n), do: {:reply, n, n}
  def handle_call(:stop_now, _from, n), do: {:stop, :normal, n}
  def handle_cast(:stop, n), do: {:stop, :normal, n}
end

# a server whose callback protects a call to another server
defmodule Fix.TryFx.Front do
  use GenServer
  def init(back), do: {:ok, back}

  def handle_call(:get, _from, back) do
    r =
      try do
        {:ok, GenServer.call(back, :n)}
      catch
        :exit, _ -> :unavailable
      end

    {:reply, r, back}
  end

  def get_twice(front, back) do
    a = GenServer.call(front, :get)
    GenServer.cast(back, :stop)
    b = GenServer.call(front, :get)
    {a, b}
  end
end

# Calls that need a return frame.
defmodule Fix.Frames do
  # not the last call: the addition waits for the inner call
  def count(0), do: 0

  def count(n) do
    send(self(), n)
    1 + count(n - 1)
  end

  # a receive between the calls, and the result built on the way back
  def gather(0), do: []

  def gather(n) do
    x =
      receive do
        {:note, x} -> x
      end

    rest = gather(n - 1)
    [x | rest]
  end

  def feed(to, items) do
    for x <- items, do: send(to, {:note, x})
    :fed
  end

  # a closure with effects, called through a variable
  def with_fun(peer) do
    f = make(peer)
    a = run(f, 1)
    b = run(f, 2)
    {a, b}
  end

  defp make(peer) do
    fn x ->
      send(peer, {:note, x})
      x * 10
    end
  end

  defp run(f, x), do: f.(x)

  # the closure is chosen at run time; one has effects, one has none
  def pick(peer, which) do
    f =
      case which do
        :loud ->
          fn x ->
            send(peer, {:note, x})
            :said
          end

        :quiet ->
          fn _ -> :silent end
      end

    r = run(f, 5)
    send(peer, {:note, :end})
    r
  end

  # a closure that calls a server, used twice
  def ask_through(srv) do
    ask = fn req -> GenServer.call(srv, req) end
    run(ask, :n) + run(ask, :n)
  end

  # an exception out of a closure with effects, caught by the caller
  def closure_raises(peer) do
    f = fn x ->
      send(peer, {:note, x})
      throw({:thrown, x})
    end

    try do
      run(f, 1)
    catch
      {:thrown, x} -> {:caught, x}
    end
  end

  # ... and one nobody catches
  def closure_raises_uncaught(peer) do
    f = fn x ->
      send(peer, {:note, x})
      throw({:thrown, x})
    end

    run(f, 1)
  end

  # the try is around the recursive call: every level has its handler
  def deep(0), do: throw(:bottom)

  def deep(n) do
    try do
      send(self(), n)
      deep(n - 1)
    catch
      :bottom when n == 2 -> {:caught_at, n}
    end
  end

  # a call to a dead server inside a closure, caught two frames up
  def call_in_closure(srv) do
    ref = Process.monitor(srv)
    GenServer.cast(srv, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    ask = fn -> GenServer.call(srv, :n) end

    try do
      run0(ask)
    catch
      :exit, _ -> :caught
    end
  end

  defp run0(f), do: f.()

  # two writers on a shared table, read and write inside one closure
  def bump_owner(other) do
    :ets.new(:fcnt, [:named_table, :public])
    :ets.insert(:fcnt, {:n, 0})
    send(other, :go)
    bump()

    receive do
      :bumped -> :ets.lookup_element(:fcnt, :n, 2)
    end
  end

  def bump_other(owner) do
    receive do
      :go -> :ok
    end

    bump()
    send(owner, :bumped)
    :ok
  end

  defp bump do
    run0(fn ->
      n = :ets.lookup_element(:fcnt, :n, 2)
      :ets.insert(:fcnt, {:n, n + 1})
    end)
  end
end

# Closures with effects handed to library functions.
defmodule Fix.Hof do
  defp teller(peer) do
    fn x ->
      send(peer, {:note, x})
      x * 2
    end
  end

  # the closure is a value when the library function is called
  def map(peer, items), do: Enum.map(items, teller(peer))
  def each(peer, items), do: Enum.each(items, teller(peer))
  def reduce(peer, items), do: Enum.reduce(items, 0, sum(peer))
  def filter(peer, items), do: Enum.filter(items, asker(peer))
  def find(peer, items), do: Enum.find(items, asker(peer))
  def any(peer, items), do: Enum.any?(items, asker(peer))
  def erl_map(peer, items), do: :lists.map(teller(peer), items)
  def over_map(peer), do: Enum.map(%{1 => :x, 2 => :y}, pair(peer))

  defp sum(peer) do
    fn x, acc ->
      send(peer, {:note, x})
      acc + x
    end
  end

  defp pair(peer) do
    fn {k, v} ->
      send(peer, {:note, k})
      v
    end
  end

  # asks the peer about each element and waits for the answer
  defp asker(peer) do
    fn x ->
      send(peer, {:ask, self(), x})

      receive do
        {:answer, yes} -> yes
      end
    end
  end

  def answer_even(0), do: :done

  def answer_even(n) do
    receive do
      {:ask, from, x} ->
        send(from, {:answer, rem(x, 2) == 0})
        answer_even(n - 1)
    end
  end

  # written at the call, in a function that is not one of the known loops
  def flat(peer, items) do
    Enum.flat_map(items, fn x ->
      send(peer, {:note, x})
      [x, x]
    end)
  end

  # a recursive function of the application that calls what it is given
  def my_each([], _f), do: :ok

  def my_each([x | rest], f) do
    f.(x)
    my_each(rest, f)
  end

  def own(peer, items), do: my_each(items, teller(peer))

  # a closure without effects through the same call sites
  def quiet(items), do: {Enum.map(items, double()), my_each(items, double())}
  defp double, do: fn x -> x * 2 end

  # two processes going through a list at the same time
  def racer(peer, tag) do
    Enum.map([1, 2], fn x ->
      send(peer, {:note, {tag, x}})
      x
    end)
  end
end

defmodule Fix.StackBurst do
  # The first scheduling point is inside the innermost call.
  def start(secret), do: {:ok, nest(4, secret)}
  defp nest(0, _secret), do: send(self(), :reached)
  defp nest(n, secret), do: {nest(n - 1, secret), secret}
end
