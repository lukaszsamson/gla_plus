defmodule GlaPlus.Step181RegistryPartitionsTest do
  @moduledoc """
  A `:duplicate` Registry with several partitions keeps the entries of a
  process in the partition of its pid. `lookup/2` then lists the entries
  of a key by partition and `dispatch/3` calls its function once for each.
  The model has one partition: it gave the order of registration, with
  which a check could pass wrongly. It stops now where that order would
  matter, and answers where it does not.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000

  @helpers ~S"""
    # a process that registers what it is given, and stays
    def holder(entries) do
      me = self()

      spawn_link(fn ->
        for {k, v} <- entries, do: {:ok, _} = Registry.register(:s181, k, v)
        send(me, :registered)
        receive do: (:never -> :ok)
      end)

      receive do: (:registered -> :ok)
    end

    def vals(entries), do: for({_, v} <- entries, do: v)

    # the entries of each call of the function
    def calls(k) do
      me = self()
      :ok = Registry.dispatch(:s181, k, fn entries -> send(me, {:call, vals(entries)}) end)
      called([])
    end

    def called(seen) do
      receive do
        {:call, vs} -> called(seen ++ [vs])
      after
        0 -> seen
      end
    end
  """

  defp run(kind, partitions, body) do
    Fuzz.Proc.compare(
      [
        """
        isolated(fn ->
          {:ok, _} = Registry.start_link(keys: #{inspect(kind)}, name: :s181, partitions: #{partitions}, meta: [m: 1])
          #{body}
        end)
        """
      ],
      helpers: @helpers,
      spawns: 7
    )
  end

  defp refused(result) do
    assert [{:unsupported, reason}] = result
    assert reason =~ "in a :duplicate registry with more than one partition"
  end

  @two "for v <- 1..2, do: holder([{:k, v}])"

  test "lookup/2 of a key that several processes have: refused with partitions, answered with one" do
    four = "for v <- 1..4, do: holder([{:k, v}])"
    refused(run(:duplicate, 4, four <> "\n  vals(Registry.lookup(:s181, :k))"))
    assert run(:duplicate, 1, @two <> "\n  vals(Registry.lookup(:s181, :k))") == [:same]
  end

  @tag :full
  test "dispatch/3 of a key that several processes have: refused with partitions, answered with one" do
    refused(run(:duplicate, 2, @two <> "\n  calls(:k)"))
    assert run(:duplicate, 1, @two <> "\n  calls(:k)") == [:same]
  end

  test "partitions: all that the entries of one process, or none, decide is answered" do
    assert run(:duplicate, 4, """
           {:ok, _} = Registry.register(:s181, :a, 1)
             {:ok, _} = Registry.register(:s181, :b, 2)
             holder([{:c, 3}, {:b, 4}])
             # (:b has two processes: values/3 asks for one of them)
             {vals(Registry.lookup(:s181, :a)), vals(Registry.lookup(:s181, :c)), Registry.lookup(:s181, :none),
              calls(:a), calls(:c), calls(:none), Registry.values(:s181, :b, self()),
              Registry.keys(:s181, self()), Registry.count(:s181),
              Registry.unregister(:s181, :b), vals(Registry.lookup(:s181, :b)), calls(:b)}
           """) == [:same]
  end

  @tag :full
  test "partitions: a :unique registry answers everything" do
    assert run(:unique, 4, """
           {:ok, _} = Registry.register(:s181, :a, 1)
             holder([{:b, 2}, {:c, 3}])
             holder([{:d, 4}])
             {:error, {:already_registered, _}} = Registry.register(:s181, :b, 5)
             {for(k <- [:a, :b, :c, :d, :e], do: {vals(Registry.lookup(:s181, k)), calls(k)}),
              is_pid(Registry.whereis_name({:s181, :d})), Registry.update_value(:s181, :a, &(&1 + 1)),
              Registry.keys(:s181, self()), Registry.count(:s181)}
           """) == [:same]
  end

  @tag :full
  test "a program does not see that the model remembers the partitions" do
    assert run(:duplicate, 4, """
           ask = fn f -> try do f.() rescue e -> e.__struct__ end end
             {Registry.meta(:s181, :m), Registry.meta(:s181, :partitions), Registry.put_meta(:s181, :n, 2),
              Registry.meta(:s181, :n), ask.(fn -> Registry.meta(:s181, Process.get(:no, 0)) end),
              ask.(fn -> Registry.put_meta(:s181, Process.get(:no, 0), 1) end), Registry.count(:s181),
              Registry.keys(:s181, self())}
           """) == [:same]
  end
end
