defmodule GlaPlus.Laws do
  @moduledoc """
  Laws that a library ships for the code of its users.

  A law is a scenario with its property: plain data. A library can
  therefore offer them without depending on GLA+ — a function that takes
  the user's module and returns scenarios, with the properties as
  Elixir functions of the library's own:

      defmodule MyLib.GlaLaws do
        @doc "What every implementation of MyLib.Worker has to keep."
        def scenarios(worker) do
          [
            %{
              name: "mylib_two_callers",
              modules: [MyLib.Server, worker],
              servers: [server: {MyLib.Server, []}],
              clients: [
                callerA: {worker, :run, [{:pid, :server}]},
                callerB: {worker, :run, [{:pid, :server}]}
              ],
              finally: [{__MODULE__, :nothing_lost}],
              checks: [:one_outcome]
            }
          ]
        end

        def nothing_lost(view), do: view.state.server.done == 2
      end

  and the user, in a test of a project that has GLA+ as a dependency:

      test "my worker keeps MyLib's laws" do
        GlaPlus.Laws.check!(MyLib.GlaLaws.scenarios(MyApp.Worker))
      end

  The modules are read from the compiled code of the project and its
  dependencies. See the guide "Scenarios and properties" for what a
  scenario and a property function are.
  """

  alias GlaPlus.Check

  defmodule Error do
    @moduledoc "Raised by `GlaPlus.Laws.check!/2`: the results of the laws that do not hold."
    defexception [:message, :results]
  end

  @doc "Runs every scenario; `{name, result}` for each."
  @spec run([map()]) :: [{String.t(), Check.t()}]
  def run(scenarios) when is_list(scenarios) do
    for scenario <- scenarios do
      scenario = GlaPlus.Scenario.new(scenario)
      {scenario.name, Check.run(scenario)}
    end
  end

  @doc """
  Runs every scenario and raises `GlaPlus.Laws.Error` unless each one
  passes. A pass counts only if every state within the bounds was
  explored; `exhaustive: false` takes any pass. What a random search
  (`search: {:random, ...}`) found nothing in is `:no_violation_found`,
  not a pass, and does not hold either way.
  """
  @spec check!([map()], keyword()) :: [{String.t(), Check.t()}]
  def check!(scenarios, opts \\ []) do
    results = run(scenarios)

    failed =
      Enum.reject(results, fn {_name, r} ->
        r.kind == :pass and (r.exhaustive or opts[:exhaustive] == false)
      end)

    if failed != [] do
      raise Error,
        results: failed,
        message:
          "#{length(failed)} of #{length(results)} laws do not hold:\n\n" <>
            Enum.map_join(failed, "\n\n", fn {name, r} -> "== #{name}\n" <> Check.format(r) end)
    end

    results
  end
end
