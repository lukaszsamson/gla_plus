# elixir pending_siblings.exs [N]   (default 200)
#
# A child `a` crashes under one_for_all or rest_for_one and its restart fails
# (the start function takes 1 ms and says {:error, :down}). `b`, which was
# stopped for the restart, is to be started again behind `a`. In that time
#   which      which_children says of b: :undefined, not :restarting
#   delete     delete_child(b) is :ok, and b is gone for good
#   restart    restart_child(b) starts b while a is down
#   terminate  terminate_child(a) is :ok, and b, whose end nobody asked for,
#              is never started again although the supervisor lives
#   shutdown   auto_shutdown: :all_significant: s1 ends normally while the
#              significant b waits, and the supervisor shuts down
# Each question in N supervisors; a can start again after 100 ms (in the row
# "terminate" as well), and the last look is 200 ms after that. Controls:
# one_for_one, where b goes on running (or, for shutdown, is itself the child
# whose start fails).
n = String.to_integer(List.first(System.argv()) || "200")

defmodule Pending do
  def child, do: {:ok, spawn_link(fn -> receive(do: ({:end, reason} -> exit(reason))) end)}

  # fails while the flag is up
  def flaky(flag) do
    if :atomics.get(flag, 1) == 1 do
      Process.sleep(1)
      {:error, :down}
    else
      child()
    end
  end

  def init(arg), do: {:ok, arg}

  defp spec(id, start, more \\ %{}), do: Map.merge(%{id: id, start: start}, more)
  defp plain, do: {__MODULE__, :child, []}

  defp pid(sup, id), do: List.keyfind(Supervisor.which_children(sup), id, 0) |> elem(1)

  defp finish(pid, reason) do
    ref = Process.monitor(pid)
    send(pid, {:end, reason})
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
  end

  # until the supervisor says that the start of this one is tried again
  defp wait_restarting(sup, id) do
    if pid(sup, id) != :restarting, do: wait_restarting(sup, id)
  end

  def start(strategy, children, flags \\ %{}) do
    Process.flag(:trap_exit, true)
    flags = Map.merge(%{strategy: strategy, intensity: 100_000, period: 1}, flags)
    {:ok, sup} = :supervisor.start_link(__MODULE__, {flags, children})
    sup
  end

  def round(:shutdown, strategy) do
    flag = :atomics.new(1, [])
    significant = %{restart: :transient, significant: true}
    s1 = spec(:s1, plain(), significant)
    flaky = {__MODULE__, :flaky, [flag]}

    {failing, children} =
      if strategy == :one_for_one,
        do: {:b, [s1, spec(:b, flaky, significant)]},
        else: {:a, [s1, spec(:a, flaky), spec(:b, plain(), significant)]}

    sup = start(strategy, children, %{auto_shutdown: :all_significant})
    first = pid(sup, :s1)
    :atomics.put(flag, 1, 1)
    finish(pid(sup, failing), :boom)
    wait_restarting(sup, failing)
    finish(first, :normal)

    receive do
      {:EXIT, ^sup, reason} -> {:supervisor_ended, reason}
    after
      2000 ->
        :atomics.put(flag, 1, 0)
        Process.sleep(200)
        {:supervisor_lives, b: up(sup, :b)}
    end
  end

  def round(question, strategy) do
    flag = :atomics.new(1, [])
    sup = start(strategy, [spec(:a, {__MODULE__, :flaky, [flag]}), spec(:b, plain())])
    :atomics.put(flag, 1, 1)
    finish(pid(sup, :a), :boom)
    wait_restarting(sup, :a)
    answer = ask(question, sup)
    Process.sleep(100)
    :atomics.put(flag, 1, 0)
    Process.sleep(200)
    {answer, at_the_end: [a: up(sup, :a), b: up(sup, :b)]}
  end

  defp ask(:which, sup), do: tag(pid(sup, :b))
  defp ask(:delete, sup), do: Supervisor.delete_child(sup, :b)
  defp ask(:terminate, sup), do: Supervisor.terminate_child(sup, :a)

  defp ask(:restart, sup) do
    case Supervisor.restart_child(sup, :b) do
      {:ok, _} -> {:started, a: tag(pid(sup, :a))}
      other -> other
    end
  end

  defp up(sup, id) do
    case List.keyfind(Supervisor.which_children(sup), id, 0) do
      nil -> :no_spec
      {_, pid, _, _} -> tag(pid)
    end
  end

  defp tag(pid) when is_pid(pid), do: :running
  defp tag(other), do: other
end

:logger.set_primary_config(:level, :none)
IO.puts("Elixir #{System.version()}, OTP #{:erlang.system_info(:otp_release)}")

for question <- [:which, :delete, :restart, :terminate, :shutdown],
    strategy <- [:one_for_all, :rest_for_one, :one_for_one],
    # (one_for_all stops s1 as well)
    {question, strategy} != {:shutdown, :one_for_all} do
  1..n
  |> Task.async_stream(fn _ -> Pending.round(question, strategy) end,
    max_concurrency: 20,
    timeout: 60_000
  )
  |> Enum.frequencies_by(fn {:ok, r} -> r end)
  |> IO.inspect(label: "#{question}, #{strategy}")
end
