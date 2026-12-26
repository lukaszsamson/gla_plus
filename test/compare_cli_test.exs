defmodule GlaPlus.CompareCliTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias Mix.Tasks.Gla.Compare

  @moduletag :tmp_dir

  test "invalid inputs and failed evaluation do not count as differences", %{tmp_dir: dir} do
    path = Path.join(dir, "bad.exs")

    for {args, text} <- [{[], "usage: mix gla.compare"}, {[path, path], "bad.exs"}] do
      err = capture_io(:stderr, fn -> assert catch_exit(Compare.run(args)) == {:shutdown, 3} end)
      assert err =~ text
    end

    for source <- ["%{name: ", "exit({:shutdown, 1})"] do
      File.write!(path, source)

      assert capture_io(:stderr, fn ->
               assert catch_exit(Compare.run([path, path])) == {:shutdown, 3}
             end) =~ "mix gla.compare"
    end
  end

  defp scenarios(dir, fun, values, bound \\ 100) do
    for {value, i} <- Enum.with_index(values) do
      name = "compare_#{fun}_#{i}"
      path = Path.join(dir, name <> ".exs")

      File.write!(
        path,
        inspect(
          %{
            name: name,
            files: [Path.expand("test/fixtures/compare_result.ex")],
            clients: [alice: {Fix.CompareResult, fun, [value]}],
            observe: {Fix.CompareResult, :observe},
            bounds: %{max_int: bound}
          },
          structs: false,
          limit: :infinity,
          printable_limit: :infinity
        )
      )

      path
    end
  end

  @tag :full
  @tag :tlc
  test "traces that agree for more than 20 steps show the first change", %{tmp_dir: dir} do
    paths = scenarios(dir, :crash, [23, 24])
    out = capture_io(fn -> assert catch_exit(Compare.run(paths)) == {:shutdown, 1} end)
    assert out =~ "trace (first differing step 51)"
    assert out =~ "EXITS with 23"
    assert out =~ "EXITS with 24"
    refute out =~ "sends :move"
  end

  @tag :full
  @tag :tlc
  test "a late difference inside a long terminal value stays visible", %{tmp_dir: dir} do
    prefix = String.duplicate("a", 500)
    paths = scenarios(dir, :choose, [prefix <> "left", prefix <> "right"])
    out = capture_io(fn -> assert catch_exit(Compare.run(paths)) == {:shutdown, 1} end)
    assert out =~ "terminals (first differing sorted observation 23)"
    assert out =~ "byte 501"
    assert out =~ "left"
    assert out =~ "right"
    refute out =~ prefix
  end

  @tag :full
  @tag :tlc
  test "a long improper list under a struct key", %{tmp_dir: dir} do
    key = %{__struct__: Example.Kind, payload: :owner}
    values = for tail <- [:red, :blue], do: %{key => List.duplicate(1, 25) ++ tail}
    paths = scenarios(dir, :choose, values)
    out = capture_io(fn -> assert catch_exit(Compare.run(paths)) == {:shutdown, 1} end)
    assert out =~ "before  :red"
    assert out =~ "after   :blue"
  end

  @tag :full
  @tag :tlc
  test "an inconclusive run still exits with 2", %{tmp_dir: dir} do
    paths = scenarios(dir, :crash, [23, 24], 20)

    assert capture_io(fn -> assert catch_exit(Compare.run(paths)) == {:shutdown, 2} end) =~
             "inconclusive"
  end
end
