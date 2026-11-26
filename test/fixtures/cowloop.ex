# A handler for cowboy_loop, the process that runs the loop, and a client
# that talks to it with plain messages and with system messages.
defmodule Fix.CowHandler do
  def info({:add, n}, req, total), do: {:ok, req, total + n}

  def info({:get, from}, req, total) do
    send(from, {:total, total})
    {:ok, req, total}
  end

  def info(:stop, req, total), do: {:stop, req, total}

  def terminate(reason, _req, total) do
    send(:erlang.get(:cow_parent), {:terminated, reason, total})
    :ok
  end
end

defmodule Fix.CowLoop do
  # the process cowboy would start for a request with a loop handler
  def run(parent) do
    :erlang.put(:cow_parent, parent)
    {:ok, _req, env} = :cowboy_loop.upgrade(%{pid: parent}, %{}, Fix.CowHandler, 0)
    {:ended, env}
  end

  # a system request, as sys sends it: {system, {Pid, Tag}, Request},
  # answered with {Tag, Reply}
  def system(loop, request) do
    ref = make_ref()
    send(loop, {:system, {self(), ref}, request})

    receive do
      {^ref, reply} -> reply
    end
  end

  defp total(loop) do
    send(loop, {:get, self()})

    receive do
      {:total, t} -> t
    end
  end

  # While the loop is suspended a message waits; after the resume it is
  # handled. The state seen through sys in between is the one before it.
  def suspend_and_resume(loop) do
    send(loop, {:add, 1})
    before = total(loop)
    :ok = system(loop, :suspend)
    send(loop, {:add, 2})
    {:ok, {_req, _env, _handler, seen, _timeout}} = system(loop, :get_state)
    :ok = system(loop, :resume)
    after_resume = total(loop)
    send(loop, :stop)

    receive do
      {:terminated, reason, t} -> {before, seen, after_resume, {reason, t}}
    end
  end

  # sys:terminate while it runs
  def terminate(loop) do
    send(loop, {:add, 5})
    :ok = system(loop, {:terminate, :shutdown_now})

    receive do
      {:terminated, reason, t} -> {reason, t}
    end
  end

  # another client that adds at any moment
  def adder(loop, n) do
    send(loop, {:add, n})
    :added
  end
end
