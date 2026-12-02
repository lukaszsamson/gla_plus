# Runs a client of Fix.Plan on a real node: waits for the pid of the other
# side, runs, and keeps the result where the test can ask for it.
defmodule Fix.PlanRun do
  def start(fun) do
    spawn(fn ->
      receive do
        {:go, other} ->
          result =
            try do
              {:ok, apply(Fix.Plan, fun, [other])}
            catch
              kind, reason -> {kind, reason}
            end

          :persistent_term.put(:plan_result, result)
          receive do: (:never -> :ok)
      end
    end)
  end

  def result, do: :persistent_term.get(:plan_result, :none)
end
