Code.require_file("client.ex", __DIR__)
alias Campaign.FinchClient

{registry, pool} = FinchClient.start()

for mode <- [:cancel, :queued, :granted, :race] do
  results =
    for _ <- 1..10 do
      task =
        Task.async(fn ->
          result = FinchClient.use_pool(pool, mode)
          {:messages, []} = Process.info(self(), :messages)
          result
        end)

      {result, {0, 1}} = Task.await(task)

      case mode do
        :cancel -> :cancelled = result
        :queued -> :unserved = result
        :granted -> :served = result
        :race -> true = result in [:served, :unserved]
      end

      result
    end

  IO.inspect(Enum.frequencies(results), label: Atom.to_string(mode))
end

:ok = NimblePool.stop(pool)
:ok = Supervisor.stop(registry)
