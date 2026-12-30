defmodule Fix.Step215Calls do
  # What a call from outside the module finds (exported functions only),
  # captures made from values, function_exported?/3 with wrong arguments,
  # segments that take the rest of a binary (test/step215_calls_test.exs).

  defp work(p, x), do: send(p, {:did, x})
  defp hidden(n), do: n + 4
  def keep(p), do: {work(p, 0), hidden(3)}
  def id(x), do: x
  def pub(x), do: {:pub, x}

  defmacrop error(do: body) do
    quote do
      try do
        unquote(body)
      rescue
        e -> e.__struct__
      catch
        kind, reason -> {kind, reason}
      end
    end
  end

  # ---- a private function from outside

  def private_local, do: {hidden(3), (&hidden/1).(3), Enum.map([1, 2], &hidden/1)}
  def private_remote, do: error(do: __MODULE__.hidden(3))
  def private_apply, do: error(do: apply(__MODULE__, :hidden, [3]))
  def private_capture, do: error(do: (&__MODULE__.hidden/1).(3))
  def private_mapped, do: error(do: Enum.map([1, 2], &__MODULE__.hidden/1))

  def private_of_variable do
    m = id(__MODULE__)
    error(do: m.hidden(3))
  end

  def private_captured_of_variable do
    m = id(__MODULE__)
    f = &m.hidden/1
    {is_function(f, 1), error(do: f.(3))}
  end

  # (the arguments are evaluated first)
  def private_arguments do
    Process.put(:x, 0)
    error(do: __MODULE__.hidden(Process.put(:x, 1)))
    Process.get(:x)
  end

  def private_spawn do
    {_, ref} = spawn_monitor(__MODULE__, :work, [self(), 1])

    reason =
      receive do
        {:DOWN, ^ref, _, _, {r, stack}} when is_list(stack) -> r
        {:DOWN, ^ref, _, _, r} -> r
      end

    {reason, got()}
  end

  def private_spawn_link do
    Process.flag(:trap_exit, true)
    p = spawn_link(__MODULE__, :work, [self(), 1])

    receive do
      {:EXIT, ^p, {r, _}} -> {r, got()}
      {:EXIT, ^p, r} -> {r, got()}
    end
  end

  def private_plain_spawn do
    p = spawn(__MODULE__, :work, [self(), 1])
    ref = Process.monitor(p)
    receive do: ({:DOWN, ^ref, _, _, _} -> got())
  end

  defp got do
    receive do
      {:did, x} -> x
    after
      0 -> :none
    end
  end

  # ---- private callbacks

  defmodule Continue do
    def init(p), do: {:ok, p, {:continue, :go}}

    defp handle_continue(:go, p) do
      send(p, :continued)
      {:noreply, p}
    end

    def handle_call(:k, _, p), do: handle_continue(:go, p)
  end

  defmodule Terminate do
    def init(p) do
      Process.flag(:trap_exit, true)
      {:ok, p}
    end

    defp terminate(_, p), do: send(p, :terminated)
    def handle_call(:k, _, p), do: {:reply, terminate(:k, p), p}
  end

  defmodule PublicTerminate do
    def init(p) do
      Process.flag(:trap_exit, true)
      {:ok, p}
    end

    def terminate(_, p), do: send(p, :terminated)
  end

  defmodule Call do
    def init(p), do: {:ok, p}
    defp handle_call(:k, _, p), do: {:reply, :called, p}
    def handle_cast(_, p), do: {:noreply, elem(handle_call(:k, 0, p), 2)}
  end

  defmodule Cast do
    def init(p), do: {:ok, p}
    defp handle_cast(:k, p), do: {:noreply, p}
    def handle_call(_, _, p), do: {:reply, handle_cast(:k, p), p}
  end

  defmodule Statem do
    def callback_mode, do: :handle_event_function

    def init(p) do
      Process.flag(:trap_exit, true)
      {:ok, :a, p}
    end

    def handle_event(_, :x, _, p) do
      terminate(:x, :a, p)
      :keep_state_and_data
    end

    defp terminate(_, _, p), do: send(p, :terminated)
  end

  defp ended(ref) do
    receive do
      {:DOWN, ^ref, _, _, {r, stack}} when is_list(stack) -> r
      {:DOWN, ^ref, _, _, r} -> r
    end
  end

  # (monitored before or after its end)
  def continue do
    {:ok, s} = GenServer.start(Continue, self())
    reason = ended(Process.monitor(s))
    {reason in [:undef, :noproc], told(:continued)}
  end

  def terminate do
    {:ok, s} = GenServer.start(Terminate, self())
    GenServer.stop(s)
    told(:terminated)
  end

  def public_terminate do
    {:ok, s} = GenServer.start(PublicTerminate, self())
    GenServer.stop(s)
    told(:terminated)
  end

  def statem_terminate do
    {:ok, s} = :gen_statem.start(Statem, self(), [])
    :gen_statem.stop(s)
    told(:terminated)
  end

  def call do
    {:ok, s} = GenServer.start(Call, self())

    try do
      GenServer.call(s, :k, :infinity)
    catch
      :exit, {{r, _}, _} -> r
      :exit, {r, _} -> r
    end
  end

  def cast do
    {:ok, s} = GenServer.start(Cast, self())
    ref = Process.monitor(s)
    GenServer.cast(s, :k)
    ended(ref)
  end

  defp told(what) do
    receive do
      ^what -> true
    after
      0 -> false
    end
  end

  # ---- captures made from values

  def capture_is do
    m = id(__MODULE__)
    f = &m.pub/1

    {is_function(f), is_function(f, 1), is_function(f, 2), f == (&__MODULE__.pub/1),
     f === id(&__MODULE__.id/1), [f] == [Function.capture(m, :pub, id(1))]}
  end

  def capture_called do
    m = id(__MODULE__)
    f = &m.pub/1

    {f.(1), Enum.map([1, 2], f), apply(f, [3]),
     Task.await(Task.async(fn -> f.(4) end), :infinity)}
  end

  def names, do: [{__MODULE__, :pub}]

  def capture_of_values do
    [{m, f}] = id(names())
    Function.capture(m, f, id(1)).(7)
  end

  def capture_wrong_arity do
    m = id(__MODULE__)
    f = &m.id/1
    error(do: f.(1, 2))
  end

  def capture_bad do
    m = id(__MODULE__)

    {error(do: Function.capture(m, id("id"), 1)), error(do: Function.capture(m, :id, id(-1))),
     error(do: Function.capture(m, :id, 256)), error(do: Function.capture(m, :id, id(:x))),
     error(do: Function.capture(id(1), :id, 1))}
  end

  def capture_effects do
    m = id(__MODULE__)
    Enum.each([1, 2], &m.tell/1)
    for _ <- 1..2, do: receive(do: ({:told, x} -> x))
  end

  def tell(x), do: send(self(), {:told, x})

  # (stops the check: not a function of the module)
  def capture_unknown do
    m = id(__MODULE__)
    f = &m.pub/2
    is_function(f, 2)
  end

  # ---- the rest of a binary in units

  def bins, do: [<<>>, <<9>>, <<9, 0>>, <<9, 0, 1>>, <<9, 0, 1, 2>>, <<9, 0, 1, 2, 3>>, <<1::48>>]

  def unit_whole do
    for b <- id(bins()) do
      case b do
        <<r::binary-unit(24)>> -> {24, r}
        <<r::binary-unit(16)>> -> {16, r}
        <<r::binary-unit(12)>> -> {12, r}
        <<r::binary-unit(4)>> -> {4, r}
      end
    end
  end

  def unit_rest do
    for b <- id(bins()) do
      case b do
        <<h, r::binary-unit(16)>> -> {h, r}
        <<h, _::binary-unit(24)>> -> h
        _ -> :no
      end
    end
  end

  defp even?(<<_::binary-unit(16)>>), do: true
  defp even?(_), do: false
  def unit_head, do: Enum.map(id([:a | bins()]), &even?/1)

  def unit_built do
    for b <- id([:a | bins()]) do
      {error(do: <<b::binary-unit(16)>>), error(do: <<7, b::binary-unit(24), 8>>),
       error(do: <<b::binary-unit(2), b::bitstring>>)}
    end
  end

  # ---- function_exported?/3

  def exported do
    m = id(__MODULE__)

    {function_exported?(__MODULE__, :pub, 1), function_exported?(__MODULE__, :hidden, 1),
     function_exported?(m, id(:pub), id(1)), function_exported?(m, :pub, 2),
     function_exported?(m, id(:pub), -1), function_exported?(__MODULE__, :pub, -1),
     function_exported?(m, nil, 0)}
  end

  def exported_large_arity do
    m = id(__MODULE__)

    {function_exported?(__MODULE__, :pub, 4_294_967_297),
     function_exported?(m, :pub, -4_294_967_295), function_exported?(m, id(:pub), 4_294_967_297),
     function_exported?(__MODULE__, :pub, 65_537),
     error(do: function_exported?(__MODULE__, :pub, 576_460_752_303_423_489))}
  end

  def exported_wrong do
    m = id(__MODULE__)

    [
      error(do: function_exported?(__MODULE__, id("run"), 0)),
      error(do: function_exported?(__MODULE__, :run, :oops)),
      error(do: function_exported?(__MODULE__, :run, id("0"))),
      error(do: function_exported?(m, nil, id(nil))),
      error(do: function_exported?(id("M"), :run, 0)),
      error(do: function_exported?(1, :run, 0)),
      error(do: function_exported?(id(1), id(:run), 0)),
      error(do: function_exported?(__MODULE__, throw(:first), :oops))
    ]
  end

  def exported_in_fn,
    do: Enum.map([:pub, 1, "v", nil], &error(do: function_exported?(__MODULE__, &1, 1)))
end
