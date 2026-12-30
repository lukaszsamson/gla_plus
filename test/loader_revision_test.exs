defmodule GlaPlus.LoaderRevisionTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}

  @moduletag :tmp_dir

  @tag :full
  @tag :tlc
  test "changing a required macro recompiles an unchanged caller, including on revert", %{
    tmp_dir: dir
  } do
    mac = Path.join(dir, "macro.ex")
    caller = Path.join(dir, "caller.ex")

    File.write!(caller, """
    defmodule Fix.MacroClient do
      require Fix.Revision
      def run, do: Fix.Revision.value()
    end
    """)

    for value <- [1, 2, 1] do
      File.write!(mac, "defmodule Fix.Revision do\n defmacro value, do: #{value}\nend")

      result =
        Check.run(
          %{
            name: "macro_revision",
            files: [mac, caller],
            clients: [alice: {Fix.MacroClient, :run, []}],
            checks: [:one_outcome]
          },
          cache: false
        )

      assert result.terminals == [%{alice: {:ok, value}}]
      assert apply(Fix.MacroClient, :run, []) == value
    end
  end

  test "only one revision of a file stays in the source cache", %{tmp_dir: dir} do
    path = Path.expand("edited.ex", dir)

    for i <- 1..8 do
      File.write!(path, "defmodule Fix.ManyRevisions do\n def run, do: #{i}\nend")
      [{Fix.ManyRevisions, _}] = Loader.compile_file(path)
      assert apply(Fix.ManyRevisions, :run, []) == i
    end

    keys =
      for {key, _} <- :persistent_term.get(),
          is_tuple(key),
          elem(key, 0) == Loader,
          path in Tuple.to_list(key),
          do: key

    assert length(keys) == 1
  end
end
