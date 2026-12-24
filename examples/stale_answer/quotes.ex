# A desk that takes 30 ms for a price, and a caller that waits 50 ms for
# the answer and then asks again: messages, without GenServer.call. A
# caller alone is answered in time. Of two, the second gets the answer to
# its first question after it has asked again, and the second answer
# stays in its mailbox.
defmodule Example.Desk do
  use GenServer

  def init(price), do: {:ok, price}

  # the answer goes where the question says, with the question's tag
  def handle_info({:price, to, tag}, price) do
    Process.sleep(30)
    send(to, {tag, price})
    {:noreply, price}
  end
end

defmodule Example.Caller do
  # the bug: every answer looks the same
  def ask(desk) do
    send(desk, {:price, self(), :answer})

    receive do
      {:answer, price} -> {price, :in_time}
    after
      50 ->
        send(desk, {:price, self(), :answer})

        receive do
          {:answer, price} -> {price, :asked_again}
        end
    end
  end

  # the repair: an alias for each question. It ends with the monitor,
  # and what is sent to it afterwards goes nowhere.
  def ask_by_alias(desk) do
    question = ask_once(desk)

    receive do
      {^question, price} -> answered(question, price, :in_time)
    after
      50 ->
        Process.demonitor(question, [:flush])

        # (the answer can have come just before that)
        receive do
          {^question, price} -> {price, :in_time}
        after
          0 ->
            again = ask_once(desk)

            receive do
              {^again, price} -> answered(again, price, :asked_again)
            end
        end
    end
  end

  defp answered(question, price, how) do
    Process.demonitor(question, [:flush])
    {price, how}
  end

  defp ask_once(desk) do
    question = Process.monitor(desk, alias: :demonitor)
    send(desk, {:price, question, question})
    question
  end
end

defmodule Example.CallerLaws do
  # for cover_finally: a caller did ask again
  def asked_again(view), do: how(view.result.alice) or how(view.result.bob)

  defp how(result), do: match?({:ok, {_price, :asked_again}}, result)
end
