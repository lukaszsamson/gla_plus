defmodule Fix.Review12 do
  def id(x), do: Process.get(:absent, x)
  def stop, do: exit(:GLA_SUCCESS_REACHED)
  def new_table, do: :ets.new(:example, [])

  def cancel do
    r = Process.send_after(self(), :later, 10)
    Process.cancel_timer(r, async: true, info: true)
    Process.cancel_timer(r)
  end

  def got_ack(view) do
    Enum.any?(view.messages.c1, fn
      {:cancel_timer, _, value} -> is_integer(value)
      _ -> false
    end)
  end
end
