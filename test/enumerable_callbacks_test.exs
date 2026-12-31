defmodule GlaPlus.EnumerableCallbacksTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tmp_dir
  @moduletag :tlc

  # Separate files keep a mention of Task.async_stream out of the other
  # translations. The protocol is chosen once per scenario.
  defp check(dir, name, source, stubs \\ %{}) do
    file = Path.join(dir, "client.ex")
    mod = Module.concat(Fix, name)

    File.write!(file, """
    defmodule #{inspect(mod)} do
      #{source}
      def results(view), do: view.result
    end
    """)

    result =
      Check.run(%{
        name: "enumerable_#{name}",
        files: [file],
        clients: [alice: {mod, :run, [[1, 2]]}],
        stubs: stubs,
        keep_alive: [:alice],
        observe: {mod, :results},
        bounds: %{max_spawns: 3, max_int: 5000}
      })

    assert result.kind == :pass and result.exhaustive, Check.format(result)
    [%{alice: {:ok, actual}}] = result.terminals
    {actual, mod, File.read!(Path.join(result.dir, "GlaCode.tla"))}
  end

  test "membership and slicing do not reach the task supervisor", %{tmp_dir: dir} do
    {value, mod, code} =
      check(dir, :Membership, """
      def run(xs), do: {2 in xs, 3 in xs, Enum.slice(xs, 0, 1)}
      """)

    assert value == mod.run([1, 2])
    refute code =~ "lib/gla_plus/models/task_stream.ex:"
    refute code =~ "lib/dynamic_supervisor.ex:"
  end

  @tag :full
  test "a task stream can fall back to its own reducer", %{tmp_dir: dir} do
    {value, mod, _} =
      check(dir, :StreamMember, """
      def run(xs) do
        stream = Task.async_stream(xs, &(&1 + 1), max_concurrency: 1, timeout: :infinity)
        Enum.member?(stream, {:ok, 3})
      end
      """)

    assert value == mod.run([1, 2])
  end

  @tag :full
  test "a protocol stub can name a different reducer", %{tmp_dir: dir} do
    {value, _, _} =
      check(
        dir,
        :OtherReducer,
        """
        def run(_xs), do: Enum.count_until(%{a: 1}, 3)
        def count(_), do: {:error, __MODULE__}
        def reduce(_, acc, fun), do: Enumerable.List.reduce([:x, :y], acc, fun)
        """,
        %{{Enumerable, :count, 1} => {Fix.OtherReducer, :count}}
      )

    assert value == 2
  end
end
