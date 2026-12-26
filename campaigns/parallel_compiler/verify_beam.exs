Code.require_file("checker.ex", __DIR__)

file =
  Path.join(
    System.tmp_dir!(),
    "gla_callback_#{System.pid()}_#{System.unique_integer([:positive])}.ex"
  )

File.write!(
  file,
  """
  defmodule ModA do
    @after_verify {Campaign.Verify, :verified}
  end
  """,
  [:exclusive]
)

try do
  {[ModA], {1, [ModA]}} = Campaign.Verify.compile([file])
after
  File.rm!(file)
end

for slots <- [1, 2] do
  {peak, [ModA, ModB]} = Campaign.Verify.run(slots)
  true = peak >= 1 and peak <= slots
end
