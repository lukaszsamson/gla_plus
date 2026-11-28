# A client that starts a timer and returns: with timers that never fire
# the pass does not cover what the timer would do.
defmodule Fix.PendingTimer do
  def run do
    Process.send_after(self(), :tick, 1000)
    :started
  end
end
