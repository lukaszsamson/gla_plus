defmodule GlaPlus.MatrixShardsTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  defp assign(dir, shard, vms) do
    out = Path.join(dir, String.replace(shard, "/", "-") <> "-#{vms}")
    File.mkdir_p!(out)
    args = ["-v", "out=#{out}", "-v", "parts=#{vms}", "-v", "shard=#{shard}"]

    args = args ++ ["-f", "scripts/assign.awk", Path.join(dir, "weights")]

    case System.cmd("awk", args, stderr_to_stdout: true) do
      {"", 0} ->
        for file <- Path.wildcard(Path.join(out, "*.files")), do: String.split(File.read!(file))

      {message, _} ->
        {:error, message}
    end
  end

  setup %{tmp_dir: dir} do
    File.write!(Path.join(dir, "weights"), "900 a\n500 b\n400 c\n300 d\n300 e\n200 f\n")
  end

  test "host membership is independent of CPU count and includes each file once", %{tmp_dir: dir} do
    all = assign(dir, "", 2)
    assert all == [["a", "d", "f"], ["b", "c", "e"]]
    [left] = assign(dir, "1/2", 1)
    right = assign(dir, "2/2", 3)
    assert [left, List.flatten(right)] == all
    assert List.flatten(assign(dir, "1/2", 4)) == left
    assert assign(dir, "1/1", 2) == all
  end

  test "refuses nonexistent and empty shards", %{tmp_dir: dir} do
    for bad <- ~w(0/2 2/1 1/0 1/7 1/2/3 x) do
      assert {:error, _} = assign(dir, bad, 2)
    end
  end
end
