Code.require_file("repeat.ex", __DIR__)
ExUnit.start(autorun: false, max_cases: 1, formatters: [], seed: 0, repeat_until_failure: 1)
Process.register(self(), :observer)

for mod <- [JobA, JobB, JobC, JobD] do
  defmodule mod do
    use ExUnit.Case,
      async: __MODULE__ != JobD,
      group: if(__MODULE__ == JobB, do: :database),
      parameterize: if(__MODULE__ == JobB, do: [%{n: 1}, %{n: 2}])

    test "record the invocation", context do
      config = __MODULE__.__ex_unit__(:config)
      send(:observer, {:ran, {__MODULE__, config.async?, config.group, Map.take(context, [:n])}})
    end
  end
end

# JobB is already registered by the module definition.
%{failures: 0, total: 5} = ExUnit.run([JobB])
{first, second} = Enum.split(Campaign.Repeat.collect([]), 5)
true = Campaign.Repeat.valid?({first, second})
IO.inspect(first, label: "first")
IO.inspect(second, label: "repeat")
