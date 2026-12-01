# A supervision tree and a law about how it recovers
# (test/step70_supervision_law_test.exs).
defmodule Fix.TreeLaw.Worker do
  use GenServer

  def start_link(id), do: GenServer.start_link(__MODULE__, id, name: id)

  # tells the observer that it is up: the order of these messages is the
  # order in which the children were initialised
  def init(id) do
    send(:obs, {:up, id, self()})
    {:ok, id}
  end
end

defmodule Fix.TreeLaw do
  @moduledoc false

  # the tree, then one crash of the middle child
  def run(strategy) do
    children =
      for id <- [:wa, :wb, :wc] do
        %{id: id, start: {Fix.TreeLaw.Worker, :start_link, [id]}}
      end

    {:ok, sup} = Supervisor.start_link(children, strategy: strategy)
    Process.exit(Process.whereis(:wb), :kill)
    sup
  end

  # A supervisor that forgets to replace a dead child.
  def ignore_exit(_pid, _reason, state), do: {:ok, state}

  # Leave a burst larger than the configured intensity in the OTP
  # supervisor's restart history.
  def too_many_restarts(state) do
    {:ok, put_elem(state, 7, List.duplicate(0, elem(state, 5) + 1))}
  end

  def observer, do: :ok

  @doc """
  The law of this tree: wc depends on wb, wa on neither. So after wb
  has crashed and the tree has recovered, wa is the process it was, wb
  and wc are new ones, all three are there, and wb was initialised
  before wc.
  """
  def recovers_in_order(view) do
    ups = for {:up, id, pid} <- view.messages.obs, do: {id, pid}

    # (the messages are attempts to start: a child whose init/1 then
    # returned :ignore has sent one too. So the new wb and the new wc
    # have to be alive: view.started lists the processes of the run.)
    started = view.started

    case ups do
      [wa: a, wb: b1, wc: c1, wb: b2, wc: c2] ->
        b1 != b2 and c1 != c2 and :lists.member({a, true}, started) and
          :lists.member({b2, true}, started) and
          :lists.member({c2, true}, started)

      _ ->
        false
    end
  end
end
