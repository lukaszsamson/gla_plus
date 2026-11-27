# The rest of the supervisor surface: children added and removed while it
# runs, rest_for_one, simple_one_for_one, and Task.async_stream.
defmodule Fix.SupMore.W do
  use GenServer

  def start_link(arg), do: GenServer.start_link(__MODULE__, arg)
  def start_link(pre, arg), do: GenServer.start_link(__MODULE__, {pre, arg})
  def start_named(name), do: GenServer.start_link(__MODULE__, name, name: name)
  def init(arg), do: {:ok, arg}
  def handle_call(:get, _from, s), do: {:reply, s, s}
  def handle_cast(:crash, _s), do: exit(:crashed)
end

defmodule Fix.SupMore do
  alias Fix.SupMore.W

  defp spec(id, arg), do: %{id: id, start: {W, :start_link, [arg]}}
  defp named(id), do: %{id: id, start: {W, :start_named, [id]}}

  def start_child do
    {:ok, sup} = Supervisor.start_link([spec(:a, 1)], strategy: :one_for_one)
    {:ok, b} = Supervisor.start_child(sup, spec(:b, 2))
    again = Supervisor.start_child(sup, spec(:b, 3))
    ids = for {id, _, _, _} <- Supervisor.which_children(sup), do: id
    {GenServer.call(b, :get), again == {:error, {:already_started, b}}, Enum.sort(ids)}
  end

  def terminate_restart_delete do
    {:ok, sup} = Supervisor.start_link([spec(:a, 1)], strategy: :one_for_one)
    [{:a, a, _, _}] = Supervisor.which_children(sup)
    ref = Process.monitor(a)
    t = Supervisor.terminate_child(sup, :a)

    receive do
      {:DOWN, ^ref, _, _, reason} ->
        [{:a, gone, _, _}] = Supervisor.which_children(sup)
        running = Supervisor.delete_child(sup, :nope)
        {:ok, a2} = Supervisor.restart_child(sup, :a)
        twice = Supervisor.restart_child(sup, :a)
        d1 = Supervisor.delete_child(sup, :a)
        :ok = Supervisor.terminate_child(sup, :a)
        d2 = Supervisor.delete_child(sup, :a)
        {t, reason, gone, running, a2 != a, twice, d1, d2, Supervisor.count_children(sup).specs}
    end
  end

  # the children started after the one that died are started again too
  def rest_for_one do
    {:ok, sup} =
      Supervisor.start_link([named(:r1), named(:r2), named(:r3)], strategy: :rest_for_one)

    [p1, p2, p3] = for n <- [:r1, :r2, :r3], do: Process.whereis(n)
    ref2 = Process.monitor(p2)
    ref3 = Process.monitor(p3)
    GenServer.cast(p2, :crash)

    receive do
      {:DOWN, ^ref3, _, _, why3} ->
        receive do
          {:DOWN, ^ref2, _, _, why2} ->
            # (asked after the supervisor has handled the exit)
            _ = Supervisor.which_children(sup)
            [q1, q2, q3] = for n <- [:r1, :r2, :r3], do: Process.whereis(n)
            {why2, why3, q1 == p1, q2 != p2, q3 != p3, GenServer.call(:r3, :get)}
        end
    end
  end

  def simple_one_for_one do
    {:ok, sup} =
      :supervisor.start_link(Fix.SupMore.Simple, :pre)

    {:ok, a} = :supervisor.start_child(sup, [1])
    {:ok, b} = :supervisor.start_child(sup, [2])
    n = length(:supervisor.which_children(sup))
    t = :supervisor.terminate_child(sup, a)
    {GenServer.call(b, :get), n, t, length(:supervisor.which_children(sup))}
  end

  def async_stream do
    [1, 2, 3]
    |> Task.async_stream(fn x -> x * 2 end, max_concurrency: 2)
    |> Enum.to_list()
  end
end

defmodule Fix.SupMore.Simple do
  @behaviour :supervisor

  def init(pre) do
    {:ok,
     {%{strategy: :simple_one_for_one},
      [%{id: :w, start: {Fix.SupMore.W, :start_link, [pre]}, restart: :temporary}]}}
  end
end
