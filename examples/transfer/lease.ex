# A lease that is transferred from one owner to another, and a store the
# owner writes to. An owner asks whether the lease is still its own and
# then writes; the lease can be transferred in between.
#
# The argument of the store says what it does with a write whose token
# is below the fence: :accept_all takes it, :check_token refuses it.
defmodule Example.Lease do
  use GenServer

  # the token of the present owner
  def init(store), do: {:ok, {store, 1}}

  def handle_call({:mine?, token}, _from, {_store, current} = state),
    do: {:reply, token == current, state}

  # the next owner has its token when the store knows the new fence
  def handle_call(:transfer, _from, {store, current}) do
    :ok = GenServer.call(store, {:fence, current + 1})
    {:reply, current + 1, {store, current + 1}}
  end
end

defmodule Example.Store do
  use GenServer

  # accepted: {token, the fence when it was accepted}, newest first
  def init(mode), do: {:ok, %{mode: mode, fence: 1, accepted: []}}

  def handle_call({:fence, token}, _from, state), do: {:reply, :ok, %{state | fence: token}}

  def handle_call({:write, token}, _from, state) do
    if state.mode == :check_token and token < state.fence,
      do: {:reply, :stale, state},
      else: {:reply, :ok, %{state | accepted: [{token, state.fence} | state.accepted]}}
  end
end

defmodule Example.Owner do
  # the first owner: has token 1, and asks before it writes
  def write(lease, store) do
    if GenServer.call(lease, {:mine?, 1}),
      do: GenServer.call(store, {:write, 1}),
      else: :not_mine
  end

  # the next owner: takes the lease over and writes
  def take_over(lease, store) do
    token = GenServer.call(lease, :transfer)
    GenServer.call(store, {:write, token})
  end

  # the two, one after the other
  def take_over_then_write(lease, store), do: {take_over(lease, store), write(lease, store)}
end

defmodule Example.StoreLaws do
  # (the state is nil before init/1 has returned)
  def accepted(view) do
    case view.state.store do
      nil -> []
      state -> state.accepted
    end
  end

  # for cover: the first owner was told the lease is its own, and the
  # fence has moved before its write is there
  def late_write(view) do
    case view.state.store do
      %{fence: 2} -> :lists.member({:call, {:write, 1}}, view.messages.store)
      _ -> false
    end
  end
end
