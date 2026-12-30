defmodule Fix.ReplayResults do
  def fail(reason), do: exit(reason)
  def value(value), do: value
  def never(_view), do: false

  def uncaught, do: Process.unregister(:absent)

  def rescued do
    value =
      try do
        Process.unregister(:absent)
      rescue
        ArgumentError -> :badarg
      end

    send(self(), value)
  end
end
