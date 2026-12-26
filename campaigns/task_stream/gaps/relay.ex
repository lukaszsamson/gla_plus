# The smallest shape of the reply and the :down of a stream: a message sent
# straight to c1, and one sent afterwards that goes by a third process.
defmodule TS.Relay do
  def run do
    me = self()
    relay = spawn(fn -> receive(do: (m -> send(me, m))) end)

    spawn(fn ->
      send(me, :direct)
      send(relay, :relayed)
    end)

    first = receive(do: (m -> m))
    receive(do: (_ -> first))
  end
end
