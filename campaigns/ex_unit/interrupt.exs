alias Campaign.Interrupt
alias ExUnit.{EventManager, Runner}
{base, _} = Code.eval_file(Path.join(__DIR__, "admission.exs"))

stubs =
  base.stubs
  |> Map.delete({Runner, :sigquit, 4})
  |> Map.merge(%{
    {EventManager, :start_link, 0} => {Interrupt, :manager},
    {EventManager, :sigquit, 2} => {Interrupt, :quitting},
    {EventManager, :stop, 1} => {Interrupt, :stop},
    {Runner, :safe_pdict_current, 1} => {Interrupt, :current},
    {Runner, :run_module, 5} => {Interrupt, :run_module}
  })

Map.merge(base, %{
  name: "ex_unit_interrupt",
  files: base.files ++ ["suite.ex", "interrupt.ex"],
  clients: [c1: {Interrupt, :run, []}],
  finally: [{Interrupt, :interrupted}],
  checks: [:no_stray_messages],
  stubs: stubs
})
