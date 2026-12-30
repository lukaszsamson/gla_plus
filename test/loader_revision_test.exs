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

  @tag :full
  @tag :tlc
  test "changing, adding or deleting a declared resource invalidates later callers", %{
    tmp_dir: dir
  } do
    mac = Path.join(dir, "read.ex")
    caller = Path.join(dir, "use.ex")
    data = Path.join(dir, "data")
    relative = Path.relative_to_cwd(data)

    File.write!(mac, """
    defmodule Fix.Resources do
      @external_resource #{inspect(relative)}
      @external_resource #{inspect(Path.join(dir, "absent"))}
      @data if File.exists?(#{inspect(relative)}), do: File.read!(#{inspect(relative)}), else: "0"
      defmacro value, do: @data
    end
    """)

    File.write!(caller, """
    defmodule Fix.ReadResource do
      require Fix.Resources
      def run, do: Fix.Resources.value()
    end
    """)

    scenario = %{
      name: "resource_revision",
      files: [mac, caller],
      clients: [alice: {Fix.ReadResource, :run, []}],
      checks: [:one_outcome]
    }

    for value <- [nil, "1", "2", nil] do
      if value, do: File.write!(data, value), else: File.rm(data)
      result = Check.run(scenario, cache: true)
      assert result.terminals == [%{alice: {:ok, value || "0"}}]
      assert apply(Fix.ReadResource, :run, []) == (value || "0")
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
