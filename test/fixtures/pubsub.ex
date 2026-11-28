# Phoenix.PubSub with its default adapter (PG2), unmodified, on one node.
defmodule Fix.PS.Stubs do
  # Module.concat/2 for an atom and a string
  def concat(a, b), do: String.to_atom(Atom.to_string(a) <> "." <> b)
  def loaded?(_mod), do: true
  # the adapter's pick among its broadcast groups: there is one
  def phash2(_term, _range), do: 0
end

defmodule Fix.PS do
  @ps Fix.PS.Bus

  # The names the library makes while it runs (Module.concat/2, string
  # interpolation into an atom). The model knows the atoms that are
  # written somewhere in the scenario's code, so they are written here.
  def atoms,
    do: [
      Fix.PS.Bus.Supervisor,
      Fix.PS.Bus.Adapter,
      :"Elixir.Fix.PS.Bus.Adapter_supervisor",
      :"Elixir.Fix.PS.Bus.Adapter_1"
    ]

  # what Phoenix.PubSub.Application starts (the pg scope), then the pubsub
  def boot(clients) do
    {:ok, _} = :pg.start_link(Phoenix.PubSub)

    {:ok, _} =
      Supervisor.start_link([{Phoenix.PubSub, name: @ps, pool_size: 1}], strategy: :one_for_one)

    for c <- clients, do: send(c, :go)
    :booted
  end

  # subscribes, tells the publisher, takes one message
  def sub(pub) do
    receive do
      :go ->
        :ok = Phoenix.PubSub.subscribe(@ps, "topic")
        send(pub, :ready)

        receive do
          msg -> msg
        end
    end
  end

  def pub(n) do
    receive do
      :go ->
        for _ <- 1..n, do: receive(do: (:ready -> :ok))
        Phoenix.PubSub.broadcast(@ps, "topic", {:news, 1})
    end
  end

  # the publisher is a subscriber too: broadcast_from leaves it out
  def pub_from do
    receive do
      :go ->
        :ok = Phoenix.PubSub.subscribe(@ps, "topic")
        receive(do: (:ready -> :ok))
        :ok = Phoenix.PubSub.broadcast_from(@ps, self(), "topic", {:news, 2})

        receive do
          {:news, _} -> :got_my_own
        after
          0 -> :not_mine
        end
    end
  end

  # publishes without waiting for the subscriber: it may come too late
  def pub_now do
    receive do
      :go -> Phoenix.PubSub.broadcast(@ps, "topic", {:news, 3})
    end
  end

  def sub_maybe do
    receive do
      :go ->
        :ok = Phoenix.PubSub.subscribe(@ps, "topic")

        receive do
          msg -> msg
        after
          50 -> :nothing
        end
    end
  end
end
