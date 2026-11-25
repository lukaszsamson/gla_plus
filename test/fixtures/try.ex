# try / catch / rescue / after around code without effects.
defmodule Fix.Try do
  def rescue_badarg do
    try do
      :erlang.hd(:lists.reverse([]))
    rescue
      ArgumentError -> :rescued
    end
  end

  def rescue_raise do
    try do
      raise ArgumentError, "no"
    rescue
      e in ArgumentError -> {:rescued, e.message}
    end
  end

  def rescue_other do
    try do
      raise "boom"
    rescue
      ArgumentError -> :wrong
    end
  end

  def catch_throw do
    try do
      throw(:ball)
    catch
      :throw, v -> {:caught, v}
    end
  end

  def catch_exit do
    try do
      exit(:bye)
    catch
      :exit, r -> {:exit, r}
    end
  end

  def no_error do
    try do
      1 + 1
    catch
      _, _ -> :never
    else
      2 -> :two
    end
  end

  def uncaught_throw do
    throw(:nobody)
  end

  # the table keeps what was written before the raise; the cleanup runs once
  def ets_then_raise do
    t = :ets.new(:try_tab, [:set])

    r =
      try do
        :ets.insert(t, {:a, 1})
        :erlang.error(:failed)
      catch
        :error, :failed -> :caught
      after
        :ets.insert(t, {:runs, length(:ets.lookup(t, :runs)) + 1})
      end

    {r, :ets.lookup(t, :a), :ets.lookup(t, :runs)}
  end

  def after_reraises do
    t = :ets.new(:try_tab2, [:set])

    try do
      try do
        exit(:inner)
      after
        :ets.insert(t, {:cleaned, true})
      end
    catch
      :exit, r -> {r, :ets.lookup(t, :cleaned)}
    end
  end

  # a table that is gone: what DBConnection.Holder does
  def lookup_gone do
    t = :ets.new(:try_tab3, [:set])
    :ets.delete(t)

    try do
      :ets.lookup(t, :conn)
    rescue
      ArgumentError -> :gone
    else
      rows -> {:rows, rows}
    end
  end

  def in_closure do
    Enum.map([1, 0], fn n ->
      try do
        div(4, n)
      rescue
        ArithmeticError -> :div_by_zero
      end
    end)
  end

  def reraise_in_rescue do
    try do
      :erlang.error(:first)
    rescue
      e -> reraise e, __STACKTRACE__
    end
  end

  # a send inside the protected part is not supported yet
  def with_effect(pid) do
    try do
      send(pid, :hello)
    catch
      _, _ -> :error
    end
  end
end
