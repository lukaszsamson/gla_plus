alias Campaign.{Admission, Failures}
alias ExUnit.{EventManager, Runner, RunnerStats}
{base, _} = Code.eval_file(Path.join(__DIR__, "admission.exs"))

stubs =
  base.stubs
  |> Map.drop([{Runner, :run_module, 5}, {RunnerStats, :get_failure_counter, 1}])
  |> Map.merge(%{
    {EventManager, :start_link, 0} => {Failures, :manager},
    {EventManager, :add_handler, 3} => {Failures, :stats},
    {EventManager, :module_started, 2} => {Admission, :ignore},
    {EventManager, :module_finished, 2} => {Admission, :ignore},
    {EventManager, :test_started, 2} => {Admission, :ignore},
    {EventManager, :test_finished, 2} => {Failures, :report},
    {ExUnit.Filters, :eval, 4} => {Failures, :include_test},
    {Runner, :spawn_test, 3} => {Failures, :fail}
  })

Map.merge(base, %{
  name: "ex_unit_failures",
  files: base.files ++ ["suite.ex", "failures.ex"],
  modules: base.modules ++ [RunnerStats, ExUnit.FailuresManifest],
  clients: [c1: {Failures, :run, [2, 1]}],
  finally: [{Failures, :limited, [2]}],
  cover_finally: [{Failures, :both_attempted}, {Failures, :second_first}],
  stubs: stubs
})
