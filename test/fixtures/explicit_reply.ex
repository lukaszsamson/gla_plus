defmodule Fix.ExplicitReply do
  use GenServer

  def init(mode), do: {:ok, mode}

  def run(a, b, helper), do: GenServer.call(a, {:start, b, helper}, :infinity)

  def handle_call({:start, b, helper}, _from, mode) do
    {:reply, GenServer.call(b, {:request, helper}, :infinity), mode}
  end

  def handle_call({:request, helper}, from, :later) do
    {:noreply, from, {:continue, helper}}
  end

  def handle_call({:request, helper}, from, :now), do: delegate(from, helper)

  def handle_call(:back, _from, mode), do: {:reply, :ok, mode}

  def handle_continue(helper, from), do: delegate(from, helper)

  defp delegate({caller, _} = from, helper) do
    send(helper, from)
    :ok = GenServer.call(caller, :back, :infinity)
    {:noreply, :done}
  end

  def help(how) do
    receive do
      from ->
        case how do
          :elixir ->
            GenServer.reply(from, :done)

          :otp ->
            :gen_server.reply(from, :done)

          :statem ->
            :gen_statem.reply(from, :done)

          :sometimes ->
            if GlaPlus.Model.choose([true, false]) do
              GenServer.reply(from, :done)
            else
              Process.put(:held, from)
              loop()
            end
        end
    end
  end

  # No global deadlock. A checker that drops the edge sees only the
  # successful terminal on the other branch.
  defp loop do
    send(self(), :next)
    receive do: (:next -> loop())
  end
end

defmodule Fix.ExplicitReply.Timer do
  @behaviour :gen_statem

  def callback_mode, do: :handle_event_function
  def init(nil), do: {:ok, :ready, nil}

  def handle_event(:info, from, :ready, nil),
    do: {:keep_state_and_data, [{{:timeout, from}, 1, :answer}]}

  def handle_event({:timeout, from}, :answer, :ready, nil) do
    GenServer.reply(from, :done)
    :keep_state_and_data
  end
end
