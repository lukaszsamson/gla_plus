# A '$gen_call' message written by hand whose From is no {pid, tag}.
defmodule GS.OddCall do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(owner), do: {:ok, :a, owner}

  def handle_event(type, content, :a, owner) do
    send(owner, {:event, type, content})
    :keep_state_and_data
  end

  def run do
    {:ok, pid} = :gen_statem.start_link(__MODULE__, self(), [])
    send(pid, {:"$gen_call", :nobody, :hello})
    receive(do: ({:event, type, content} -> {type, content}))
  end

  def ends(view), do: view.result.c1
end
