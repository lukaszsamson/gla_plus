# Nothing calls these locally. Elixir drops them from Core Erlang.
defmodule Fix.PrivateMfa.Callbacks do
  defmacro __using__(_) do
    quote do
      defp init(n), do: {:ok, n}
      defp unused(n), do: n + 1
    end
  end
end

defmodule Fix.PrivateMfa.Server do
  defp init(n), do: {:ok, n}
  def local(n), do: init(n)
end

defmodule Fix.PrivateMfa.Machine do
  defp init(n), do: {:ok, :ready, n}
  def local(n), do: init(n)
  def callback_mode, do: :handle_event_function
  def handle_event(_, _, _, _), do: :keep_state_and_data
end

defmodule Fix.PrivateMfa do
  use Fix.PrivateMfa.Callbacks
  alias __MODULE__.{Machine, Server}

  defp hidden(n), do: n + 1
  def hidden(a, b), do: a + b
  def local, do: {hidden(3), Server.local(3), Machine.local(3)}

  defp args(x), do: x

  def private_only do
    apply(__MODULE__, :args, args([:value]))
  catch
    :error, reason -> reason
  end

  def dropped, do: try_apply(__MODULE__, :unused, args([3]))

  def public_task, do: Task.await(Task.async(__MODULE__, :hidden, [3, 5]), :infinity)

  defp try_apply(m, f, a) do
    apply(m, f, a)
  catch
    :error, reason -> reason
  end

  def dynamic do
    apply(__MODULE__, :hidden, args([3]))
  rescue
    e -> e.__struct__
  end

  def mixed do
    for a <- [[3], [3, 5], :bad, [3 | :bad]] do
      try_apply(__MODULE__, :hidden, a)
    end
  end

  def variable do
    f = args(:hidden)
    apply(__MODULE__, f, [3])
  catch
    :error, reason -> reason
  end

  def init_dropped, do: result(GenServer.start(__MODULE__, 1))
  def init_server, do: result(GenServer.start(Server, 1))
  def init_machine, do: result(:gen_statem.start(Machine, 1, []))
  def init_agent, do: result(Agent.start(__MODULE__, :args, [1]))

  def get_agent do
    {:ok, pid} = Agent.start(fn -> 2 end)
    Agent.get(pid, __MODULE__, :hidden, [], :infinity)
  catch
    :exit, {{reason, stack}, _} when is_list(stack) -> reason
  end

  def task do
    Process.flag(:trap_exit, true)
    task = Task.async(__MODULE__, :args, [1])
    result(Task.yield(task, :infinity))
  end

  defp result({kind, {reason, stack}}) when is_list(stack), do: {kind, reason}
  defp result(r), do: r
end
