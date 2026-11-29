# Task.ignore/1 and the reply that stays behind (Elixir #16064, fixed by
# 4104cd687 "Flush the reply when Task.ignore/1 times out").
defmodule Fix.TaskIgnore do
  def run_only, do: Task.ignore(Task.async(fn -> :done end))

  def run do
    task = Task.async(fn -> :done end)
    result = Task.ignore(task)

    {result,
     receive do
       message -> {:stray, message}
     after
       0 -> :clean
     end}
  end
end
