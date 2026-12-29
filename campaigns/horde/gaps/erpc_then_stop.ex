# A call by :erpc that has returned, and then its node stops. The worker of the call has
# ended with the answer as its reason, which is no crash: also when the node stops later.
# (Horde.Registry.lookup/2 asks the node of the process: registry.ex, process_alive?/1.)
defmodule HC.ErpcThenStop do
  def ask(bob) do
    true = :erpc.call(node(bob), HC.ErpcThenStop, :yes, [])
    GlaPlus.Node.stop(node(bob))
  end

  def yes, do: true
  def idle, do: Process.sleep(:infinity)
end
