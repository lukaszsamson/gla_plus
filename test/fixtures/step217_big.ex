# Programs for test/step217_big_literals_test.exs.
defmodule Fix.Step217.Big do
  @moduledoc "Integers that TLC cannot represent, in comparisons."
  @big 4_294_967_295
  @low -4_294_967_295

  @doc "Every comparison of `x` with the two literals, both ways round."
  def compared(x) do
    {{x < @big, x <= @big, x > @big, x >= @big, x == @big, x === @big, x != @big, x !== @big},
     {x < @low, x <= @low, x > @low, x >= @low, x == @low, x === @low, x != @low, x !== @low},
     {@big < x, @big <= x, @big > x, @big >= x, @big == x, @big === x, @big != x, @big !== x},
     {@low < x, @low <= x, @low > x, @low >= x}, guarded(x), matched(x), timeout(x)}
  end

  def guarded(x) when is_integer(x) and x >= 0 and x <= @big, do: :timeout
  def guarded(x) when x in @low..-1//1, do: :negative
  def guarded(x) when x > @big, do: :after_numbers
  def guarded(_), do: :other

  defp matched(@big), do: :big
  defp matched({:abs, @big}), do: :abs_big
  defp matched([_, @low]), do: :list
  defp matched(%{at: @big}), do: :map
  defp matched(_), do: :none

  # (`:gen.timeout_value/1`)
  defp timeout(:infinity), do: :infinity
  defp timeout(t) when 0 <= t and t <= @big, do: t
  defp timeout({:abs, t}) when is_integer(t) and t - 5 > @big, do: :badarg
  defp timeout({:abs, t}) when is_integer(t), do: t - 5
  defp timeout(_), do: :badarg

  def all(xs), do: Enum.map(xs, &compared/1)

  def least(x), do: {min(x, @big), min(@big, x), max(x, @low), max(@low, x)}
  def leasts(xs), do: Enum.map(xs, &least/1)

  # ---- what needs the value
  def adds(x), do: x + @big > x
  def greatest(x), do: max(x, @big)
  def itself(x), do: if(x, do: @big) == @big
  def held(x), do: {x, @big} == {x, 1}
end

defmodule Fix.Step217.Requests do
  @moduledoc "A collection of requests, with OTP's own code for it."
  use GenServer
  def init(_), do: {:ok, []}
  def handle_call(:hold, _, s), do: {:noreply, s}
  def handle_call(:get, _, s), do: {:reply, :got, s}

  @doc "Asks (`:get` or `:hold`) and waits with one of the forms of a timeout."
  def run(what, timeout) do
    {:ok, server} = GenServer.start_link(__MODULE__, [])
    ids = :gen_server.send_request(server, what, :label, :gen_server.reqids_new())

    result =
      try do
        :gen_server.receive_response(ids, timeout(timeout), true)
      catch
        kind, reason -> {kind, reason}
      end

    GenServer.stop(server)

    case result do
      {answer, :label, left} -> {answer, :gen_server.reqids_size(left)}
      other -> other
    end
  end

  defp timeout({:in, ms}), do: {:abs, System.monotonic_time(:millisecond) + ms}
  defp timeout(t), do: t
end
