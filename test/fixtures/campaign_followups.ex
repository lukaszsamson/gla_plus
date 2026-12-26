# Step 190: small programs for what the campaign on Task streams left to do.
defmodule Fix.CampaignFollowups do
  # a child that is killed
  def kills_child do
    {pid, ref} = spawn_monitor(fn -> Process.sleep(:infinity) end)
    Process.exit(pid, :kill)
    receive(do: ({:DOWN, ^ref, _, _, reason} -> reason))
  end

  def ends(reason), do: exit(reason)

  # no run of it ends, and no state of it is stuck
  def forever do
    send(self(), :again)
    receive(do: (:again -> forever()))
  end

  def ask(server), do: GenServer.call(server, :get)

  def stream_crash do
    Process.flag(:trap_exit, true)

    [1]
    |> Task.async_stream(fn _ -> exit(:boom) end, max_concurrency: 1, timeout: :infinity)
    |> Enum.to_list()
  end

  # functions of the view
  def result_in(view, name, allowed), do: view.result[name] in allowed
  def result_of(view, name), do: view.result[name]
end

defmodule Fix.CampaignFollowups.Server do
  use GenServer
  def init(n), do: {:ok, n}
  def handle_call(:get, _from, n), do: {:reply, n, n}
end
