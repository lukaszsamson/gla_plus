# Calls whose target is only known when they run.
defmodule Fix.Dyn do
  # apply/3 with the module in a variable, the name written out
  def run(mod, x), do: apply(mod, :handle, [x])

  # ... and with the name in a variable too
  def run(mod, fun, x), do: apply(mod, fun, [x])

  # mod.fun(args) without apply
  def direct(mod, x), do: mod.handle(x)

  # apply/2
  def call_fun(x) do
    f = fn a, b -> a + b end
    apply(f, [x, 1])
  end

  # the arguments in a list that is a value
  def run_list(mod, fun, args), do: apply(mod, fun, args)
  def call_list(args), do: apply(fn a, b -> a - b end, args)

  def pieces(name, n) do
    {IO.iodata_to_binary(["user:", name, [" #", Integer.to_string(n)]]),
     :erlang.iolist_to_binary("plain")}
  end

  # a closure with an effect, called with its arguments in a list
  def tell_list(peer, args) do
    f = fn a, b ->
      send(peer, {:note, a + b})
      :told
    end

    apply(f, args)
  end

  # an optional callback
  def describe(mod, x) do
    if function_exported?(mod, :describe, 1), do: mod.describe(x), else: {:plain, x}
  end

  def known do
    {function_exported?(Fix.Dyn.A, :handle, 1), function_exported?(Fix.Dyn.A, :handle, 2),
     function_exported?(Fix.Dyn.A, :hidden, 1), function_exported?(Enum, :map, 2)}
  end

  # with an effect in the function that is chosen
  def tell(mod, peer), do: apply(mod, :tell, [peer])

  def note do
    receive do
      {:note, x} -> x
    end
  end
end

defmodule Fix.Dyn.A do
  def handle(x), do: {:a, hidden(x)}
  def other(x), do: {:a_other, x}
  def describe(x), do: {:described, x}
  defp hidden(x), do: x + 1

  def tell(peer) do
    send(peer, {:note, :from_a})
    :told
  end
end

defmodule Fix.Dyn.B do
  def handle(x, y), do: {:b2, x + y}

  def handle(x), do: {:b, x * 2}

  def tell(peer) do
    send(peer, {:note, :from_b})
    :told
  end
end
