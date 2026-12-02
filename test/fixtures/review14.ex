# What the fourteenth review found (test/step85_review14_test.exs).
defmodule Fix.Review14.Held do
  use GenServer
  def init(_), do: {:ok, []}
  # never answered
  def handle_call(:held, from, held), do: {:noreply, [from | held]}
end

defmodule Fix.Review14 do
  @moduledoc false

  def boom_child, do: Task.start_link(fn -> exit(:boom) end)

  # A permanent child that fails at once, twice: the supervisor gives up
  # and ends with :shutdown, which is no crash.
  def give_up do
    Process.flag(:trap_exit, true)
    spec = %{id: :w, start: {__MODULE__, :boom_child, []}, restart: :permanent}

    {:ok, sup} =
      Supervisor.start_link([spec], strategy: :one_for_one, max_restarts: 1, max_seconds: 5)

    receive do
      {:EXIT, ^sup, why} -> {:sup_exit, why}
    end
  end

  def register_gate do
    Process.register(self(), :gate)
    :ok
  end

  # The caller is a process of its own: the client goes on and finishes.
  def held_call(server) do
    spawn(fn -> GenServer.call(server, :held, :infinity) end)
    :ok
  end
end
