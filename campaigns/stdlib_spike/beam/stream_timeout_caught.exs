# elixir stream_timeout_caught.exs
# Task.async_stream with the default on_timeout: :exit, in a caller that
# catches the exit. What is left of the stream afterwards?
{:links, before} = Process.info(self(), :links)

caught =
  try do
    [:hang, :late]
    |> Task.async_stream(
      fn
        :hang -> Process.sleep(:infinity)
        :late -> Process.sleep(:infinity)
      end,
      max_concurrency: 2,
      timeout: 100
    )
    |> Enum.to_list()
  catch
    :exit, {:timeout, {mod, fun, _}} -> {:caught, mod, fun}
  end

IO.inspect(caught, label: "result")
Process.sleep(500)
{:links, links} = Process.info(self(), :links)

for pid <- links -- before do
  IO.inspect({pid, Process.alive?(pid), Process.info(pid, :current_function)},
    label: "still alive 500 ms later"
  )
end

{:messages, messages} = Process.info(self(), :messages)
IO.inspect(messages, label: "caller's mailbox")
