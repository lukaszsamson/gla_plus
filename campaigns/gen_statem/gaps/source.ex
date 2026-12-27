# The smallest program for gen_statem.erl itself (as the module gs_src).
defmodule GS.Source do
  @compile {:no_warn_undefined, :gs_src}
  def callback_mode, do: :handle_event_function
  def init(_), do: {:ok, :a, 0}
  def handle_event({:call, from}, :get, _, n), do: {:keep_state, n + 1, [{:reply, from, n}]}

  # as a program starts it
  def start_link do
    {:ok, pid} = :gs_src.start_link(__MODULE__, 0, [])
    :gs_src.call(pid, :get)
  end

  # without gen and proc_lib:start_link
  def init_it do
    me = self()
    ask(spawn(fn -> :gs_src.init_it(me, me, self(), __MODULE__, 0, []) end))
  end

  # the loop alone (enter_loop looks for the parent where proc_lib puts it)
  def loop do
    me = self()

    ask(
      spawn(fn ->
        Process.put(:"$ancestors", [me])
        :gs_src.enter_loop(__MODULE__, [], :a, 0)
      end)
    )
  end

  defp ask(pid) do
    ref = make_ref()
    send(pid, {:"$gen_call", {self(), ref}, :get})
    receive(do: ({^ref, reply} -> reply))
  end

  def ends(view), do: view.result.c1
end
