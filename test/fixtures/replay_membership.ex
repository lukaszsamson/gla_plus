defmodule Fix.ReplayMembership do
  def lock(peer) do
    id = {:key, self()}
    sites = [node(), node(peer)]
    {:global.set_lock(id, sites, 0), :global.del_lock(id, sites)}
  end

  def transaction(peer) do
    :global.trans({:key, self()}, fn -> send(peer, :held) end, [node(peer)], 0)
  end

  def both(peer) do
    :global.set_lock({:key, self()}, [node(), node(peer)], 0)
  end

  # A refusal here proves that the other caller reached its second site.
  def overtake(peer) do
    first = :global.set_lock({:key, self()}, [node()], 0)
    send(peer, if(first, do: :first, else: :go))
  end

  def remote_rival(peer) do
    id = {:key, self()}

    if :global.set_lock(id, [node()], 0) do
      :first
    else
      :global.set_lock(id, [node(peer)], 0)
    end
  end

  def local_rival do
    receive do
      :go -> :global.set_lock({:key, self()}, [node()], 0)
      :first -> :first
    end
  end

  def idle(_), do: :ok

  def reserve(peer) do
    true = :global.set_lock({:key, self()}, [node()], 0)
    send(peer, :held)
    :ok
  end

  def contend(_peer) do
    receive do: (:held -> :ok)
    false = :global.set_lock({:key, self()}, [node() | Node.list()], 0)
    # A refusal from the other node must have undone our local grant.
    :global.set_lock({:key, :other}, [node()], 0)
  end

  def default_lock(_) do
    id = {:key, self()}
    true = :global.set_lock(id)
    :global.del_lock(id)
  end

  def three(first, second) do
    sites = [node(first), node(second)]
    :global.trans({:key, self()}, fn -> :inside end, sites, 0)
  end

  def cut_after_grant(peer) do
    receive do: (:go -> :ok)

    if :global.set_lock({:key, self()}, [node()], 0) do
      :first
    else
      Node.disconnect(node(peer))
    end
  end

  def granted(peer) do
    send(peer, :go)
    {:global.set_lock({:key, self()}, [node(peer)], 0), Node.list()}
  end

  def cut(peer) do
    true = :global.set_lock({:key, self()}, [node()], 0)
    send(peer, :held)
    receive do: (:go -> :ok)
    Node.disconnect(node(peer))
  end

  def attempt(peer) do
    receive do: (:held -> :ok)
    send(peer, :go)
    :global.set_lock({:key, self()}, [node(peer)], 0)
  end

  def local(_) do
    {:ok, scope} = :pg.start_link()
    {:error, {:already_started, ^scope}} = :pg.start_link()
    :ok = :pg.join(:workers, [self()])
    {:pg.which_groups(), :pg.get_local_members(:workers) == [self()], :pg.leave(:workers, self())}
  end

  def groups(_) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :workers, self())
    :ok = :pg.join(:team, :clients, self())
    :pg.which_groups(:team)
  end

  def publish(peer) do
    {:ok, _} = :pg.start_link(:team)
    receive do: (:listening -> :ok)
    :ok = :pg.join(:team, :workers, self())
    send(peer, :published)
  end

  def listen(peer) do
    {:ok, _} = :pg.start_link(:team)
    send(peer, :listening)
    receive do: (:published -> :ok)
    :pg.get_members(:team, :workers) == [peer]
  end

  def owner(peer) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :workers, self())
    send(peer, :ready)
    receive do: (:seen -> :ok)
    :ok = :pg.leave(:team, :workers, self())
    :pg.get_local_members(:team, :workers)
  end

  def stays(peer) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :workers, self())
    send(peer, :ready)
    receive do: (:seen -> :ok)
  end

  def reader(peer) do
    {:ok, _} = :pg.start_link(:team)
    receive do: (:ready -> :ok)
    seen = :pg.get_members(:team, :workers)
    send(peer, :seen)
    seen == [peer]
  end

  def not_this(view, who, value), do: Map.get(view.result, who) != {:ok, value}
end
