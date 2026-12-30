defmodule Fix.ToolFixes do
  @moduledoc "Programs of step 197 (test/step197_tool_fixes_test.exs)."

  defmodule Point do
    defstruct x: 1, y: 2
  end

  # -- receive with a pattern that has no translation

  # (bits that do not fill a byte)
  def bits(message) do
    send(self(), message)

    receive do
      {:pkt, <<1::1, _::bitstring>>} -> :urgent
    after
      0 -> :nothing
    end
  end

  def float(message) do
    send(self(), message)

    receive do
      <<x::float-16>> when x > 0 -> :positive
    after
      0 -> :nothing
    end
  end

  # (the clause before it takes the message)
  def first(message) do
    send(self(), message)

    receive do
      {:other, x} -> x
      {:pkt, <<1::1, _::bitstring>>} -> :urgent
    after
      0 -> :nothing
    end
  end

  # (an error in a guard is still no match)
  def guarded(message) do
    send(self(), message)

    receive do
      {:n, x} when hd(x) == 1 -> :one
    after
      0 -> :nothing
    end
  end

  # -- send/3

  # (TwoNodes gives a function the process of the other node)
  def cut_written(other) do
    true = Node.disconnect(node(other))
    sent = Process.send(other, :ping, [:noconnect])
    {sent, Node.list() == []}
  end

  def cut_erlang(other) do
    true = Node.disconnect(node(other))
    :erlang.send(other, :ping, [:nosuspend, :noconnect])
  end

  def cut_value(other) do
    opts = options([:noconnect])
    true = Node.disconnect(node(other))
    Process.send(other, :ping, opts)
  end

  def cut_name(other) do
    true = Node.disconnect(node(other))
    Process.send({:tool_box, node(other)}, :ping, [:noconnect])
  end

  # (without the option the send makes the link again)
  def cut_connects(other) do
    true = Node.disconnect(node(other))
    Process.send(other, :ping, [:nosuspend])
  end

  def cut_value_connects(other) do
    opts = options([:nosuspend])
    true = Node.disconnect(node(other))
    Process.send(other, :ping, opts)
  end

  def linked(other), do: Process.send(other, :ping, [:noconnect])

  def own(_other) do
    sent = Process.send(self(), :mine, [:noconnect])

    receive do
      :mine -> sent
    end
  end

  def cuts(other), do: Node.disconnect(node(other))

  defp options(list), do: Enum.reverse(list)

  def hears(_other) do
    receive do
      :ping -> :ping
    after
      1000 -> :silence
    end
  end

  # (for a message that is to come: it is waited for, and the harness has
  # the limit)
  def gets(_other), do: receive(do: (:ping -> :ping))

  def boxed(other) do
    Process.register(self(), :tool_box)
    hears(other)
  end

  # -- atoms outside ASCII

  def pick(list), do: GlaPlus.Model.choose(list)
  def not_u(%{result: %{alice: result}}), do: result != {:ok, :ü}

  # -- functions that call each other, without effects

  defmodule Knot do
    @n 24
    for i <- 0..(@n - 1) do
      def unquote(:"f#{i}")(n) when n <= 0, do: unquote(i)

      def unquote(:"f#{i}")(n) do
        unquote(:"f#{rem(i + 1, @n)}")(n - 1) + unquote(:"f#{rem(i + 5, @n)}")(n - 3) +
          unquote(:"f#{rem(i + 7, @n)}")(n - 4)
      end
    end

    # (one that does have an effect, reached through the others)
    def g0(n) when n <= 0, do: send(self(), :end)
    def g0(n), do: g1(n - 1)
    def g1(n), do: if(n > 5, do: g2(n - 1), else: g0(n - 1))
    def g2(n), do: if(n > 9, do: g1(n - 1), else: g0(n - 1))
  end

  def knot(n), do: Knot.f0(n)

  def knot_sends(n) do
    Knot.g1(n)

    receive do
      m -> m
    end
  end

  # -- others

  def same(x), do: x
  def told(other, x), do: {is_pid(other), x}
  def never_told(%{result: %{alice: result}}), do: result == :running
  def inspected(x), do: inspect(x)

  def stream_parent do
    me = self()

    [ok: ancestors] =
      [1]
      |> Task.async_stream(fn _ -> Process.get(:"$ancestors") end, max_concurrency: 1)
      |> Enum.to_list()

    {length(ancestors), Enum.all?(ancestors, &is_pid/1), me in ancestors}
  end

  # (TLC does not finish with it: the check has to be stopped)
  def spin(n, m) do
    send(self(), n)

    receive do
      x -> spin(rem(x * 7 + GlaPlus.Model.choose([1, 2, 3]), m), m)
    end
  end
end
