Code.require_file("admission.ex", __DIR__)
ExUnit.start(autorun: false, max_cases: 2, formatters: [], seed: 0)
Process.register(self(), :admission_observer)

for mod <- [JobA, JobB, JobC, JobD] do
  defmodule mod do
    use ExUnit.Case, async: __MODULE__ != JobD

    test "report the job" do
      Campaign.Admission.job(:admission_observer, __MODULE__)
    end
  end
end

%{failures: 0, total: 4} = ExUnit.run()
result = Campaign.Admission.collect([], [])
IO.inspect(result)
true = result == Campaign.Admission.expected()
