defmodule GlaPlus.Diff.Storage do
  @moduledoc false

  @targets ~w(
    :ets.lookup :ets.lookup_element :ets.update_element :ets.update_counter
    :counters.get :counters.add :atomics.get :atomics.exchange :atomics.compare_exchange
  )

  def targets, do: @targets

  # Only the first argument is a placeholder for a fresh handle. Keep the
  # remaining arguments literal, including the shape of an ETS update list.
  def cases(target) when target in @targets do
    for [handle | args] = inputs <- arguments(target) do
      {setup, first} = fixture(handle)
      call = target <> "(" <> Enum.join([first | Enum.map(args, &literal/1)], ", ") <> ")"
      {inputs, setup <> if(handle == :invalid, do: call, else: observe(target, call, args))}
    end
  end

  defp arguments(":ets.lookup") do
    [[:table, :row], [:table, :missing], [:table, {}], [:deleted, :row], [:invalid, :row]]
  end

  defp arguments(":ets.lookup_element") do
    for pos <- [1, 2, 3, 0, -1, 4, :bad] do
      [:table, :row, pos]
    end ++ [[:table, :missing, 1], [:deleted, :row, 2]]
  end

  defp arguments(":ets.update_element") do
    for update <- [
          {2, 5},
          {3, :new},
          [],
          [{2, 1}, {2, 2}],
          {0, 5},
          {1, 5},
          {4, 5},
          {:bad, 5},
          {2},
          [{2, 5}, :bad]
        ] do
      [:table, :row, update]
    end ++ [[:table, :missing, {2, 5}], [:table, :missing, :bad]]
  end

  defp arguments(":ets.update_counter") do
    for update <- [
          1,
          {2, -1},
          {2, 1, 7, 0},
          [{2, 1}, {2, -1}],
          [],
          [1],
          [{2, 1}, 1],
          {1, 1},
          {3, 1},
          {2, :bad}
        ] do
      [:table, :row, update]
    end ++
      [
        [:table, :missing, 1],
        [:table, :missing, 1, {:default, 4}],
        [:table, :missing, [1], {:default, 4}],
        [:table, :missing, [{2, 1}, 1], {:default, 4}],
        [:table, :missing, 1, :bad],
        [:table, :missing, 1, {}],
        [:table, :missing, [{2, 1}, {3, 1}], {:default, 4}],
        [:table, :missing, [{2, 1}], {:default, 4}],
        [:table, :missing, [], {:default, 4}],
        [:table, :row, 1, {}]
      ]
  end

  defp arguments(":counters.get"), do: indices(:counter) ++ [[:atomic, 1]]
  defp arguments(":atomics.get"), do: indices(:atomic) ++ [[:counter, 1]]
  defp arguments(":counters.add"), do: writes(:counter)
  defp arguments(":atomics.exchange"), do: writes(:atomic)

  defp arguments(":atomics.compare_exchange") do
    Enum.map(indices(:atomic), &(&1 ++ [7, 9])) ++
      [[:atomic, 1, :bad, 9], [:atomic, 1, 7, :bad], [:atomic, 1, 0, :bad]]
  end

  defp indices(handle) do
    [
      [handle, 1],
      [handle, 2],
      [handle, 0],
      [handle, -1],
      [handle, 3],
      [handle, :bad],
      [:invalid, 1]
    ]
  end

  defp writes(handle) do
    Enum.map(indices(handle), &(&1 ++ [-2])) ++ [[handle, 1, :bad], [handle, 1, 0]]
  end

  defp fixture(:table), do: {"t = :ets.new(:example, [])\n:ets.insert(t, {:row, 7, :tag})\n", "t"}
  defp fixture(:deleted), do: {"t = :ets.new(:example, [])\n:ets.delete(t)\n", "t"}
  defp fixture(:counter), do: {"t = :counters.new(2, [])\n:counters.put(t, 1, 7)\n", "t"}
  defp fixture(:atomic), do: {"t = :atomics.new(2, [])\n:atomics.put(t, 1, 7)\n", "t"}
  defp fixture(:invalid), do: {"", ":invalid"}

  # Observe the row even on a failed update. A later invalid operation
  # must not leave a partial update or an inserted default behind.
  defp observe(t, call, [key | _]) when t in [":ets.update_element", ":ets.update_counter"] do
    """
    result = try do
      #{call}
    catch
      :error, :badarg -> {:error, :badarg}
    end
    {result, :ets.lookup(t, #{literal(key)})}
    """
  end

  defp observe(":counters.add", call, _) do
    "{#{call}, :counters.get(t, 1), :counters.get(t, 2)}"
  end

  defp observe(t, call, _) when t in [":atomics.exchange", ":atomics.compare_exchange"] do
    "{#{call}, :atomics.get(t, 1), :atomics.get(t, 2)}"
  end

  defp observe(_, call, _), do: call

  defp literal(value), do: inspect(value, charlists: :as_lists)
end
