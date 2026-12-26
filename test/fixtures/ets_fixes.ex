defmodule Fix.EtsFixes do
  @moduledoc """
  Uses of shared tables that the model did not take for uses, and calls of
  `:lists` with something that is no list. `n` is how long a process counts
  between two uses: 0 in the model, more on the BEAM, where it makes the rare
  outcomes likely.
  """

  defp count(0), do: :ok
  defp count(n), do: count(n - 1)

  defp two(fun) do
    me = self()
    for i <- 1..2, do: spawn(fn -> send(me, {:r, fun.(i)}) end)
    a = receive(do: ({:r, r} -> r))
    b = receive(do: ({:r, r} -> r))
    Enum.sort([a, b])
  end

  @doc "A limit that is read with info/2 and then taken."
  def limiter(n) do
    t = :ets.new(:pool, [:public, :set])

    two(fn i ->
      if :ets.info(t, :size) < 1 do
        count(n)
        :ets.insert(t, {i})
      else
        :full
      end
    end)
  end

  @doc "A named table is made unless it is there."
  def create_unless(n) do
    me = self()

    for _ <- 1..2 do
      spawn(fn ->
        r =
          if :ets.info(:gla_fix_tab) == :undefined do
            count(n)

            try do
              :ets.new(:gla_fix_tab, [:named_table, :public])
            rescue
              ArgumentError -> :taken
            end
          else
            :there
          end

        send(me, {:r, r})
        receive do: (:stop -> :ok)
      end)
    end
    |> then(fn pids ->
      a = receive(do: ({:r, r} -> r))
      b = receive(do: ({:r, r} -> r))
      refs = for p <- pids, do: Process.monitor(p)
      for p <- pids, do: send(p, :stop)
      for r <- refs, do: receive(do: ({:DOWN, ^r, _, _, _} -> :ok))
      Enum.sort([a, b])
    end)
  end

  @doc "Is there a moment at which the named table is there and empty?"
  def new_then_insert(n, reader) do
    me = self()

    pid =
      spawn(fn ->
        :ets.new(:gla_fix_new, [:named_table, :public])
        count(n)
        :ets.insert(:gla_fix_new, {:k, 1})
        send(me, :made)
        receive do: (:stop -> :ok)
      end)

    count(reader)
    seen = :ets.info(:gla_fix_new, :size)
    receive do: (:made -> :ok)
    ref = Process.monitor(pid)
    send(pid, :stop)
    receive do: ({:DOWN, ^ref, _, _, _} -> seen)
  end

  @doc "A process that asks until the table is there."
  def poll do
    me = self()

    pid =
      spawn(fn ->
        :ets.new(:gla_fix_poll, [:named_table, :public])
        receive do: (:stop -> send(me, :stopped))
      end)

    wait(:gla_fix_poll)
    send(pid, :stop)
    receive do: (:stopped -> :there)
  end

  defp wait(t), do: if(:ets.info(t) == :undefined, do: wait(t), else: :ok)

  @doc "The key is taken by who finds, by the error, that nobody has it."
  def lookup_fails(n) do
    t = :ets.new(:owners, [:public, :set])

    two(fn i ->
      try do
        :ets.lookup_element(t, :key, 2)
        :had
      rescue
        ArgumentError ->
          count(n)
          :ets.insert(t, {:key, i})
          :won
      end
    end)
  end

  @doc "The same with the lookup in a function that is handed over."
  def lookup_fails_in(n) do
    t = :ets.new(:owners, [:public, :set])

    two(fn i ->
      case tried(fn -> :ets.lookup_element(t, :key, 2) end) do
        :none ->
          count(n)
          :ets.insert(t, {:key, i})
          :won

        _ ->
          :had
      end
    end)
  end

  defp tried(fun) do
    fun.()
  rescue
    ArgumentError -> :none
  end

  @doc "The size of a private table of another process."
  def private_size do
    t = :ets.new(:mine, [:private])
    me = self()
    spawn(fn -> send(me, {:r, :ets.info(t, :size)}) end)
    :ets.insert(t, {1})
    :ets.insert(t, {2})
    receive do: ({:r, r} -> r)
  end

  @doc "A private table that becomes public before its first row."
  def opened(n, reader) do
    t = :ets.new(:opened, [:private])
    me = self()

    spawn(fn ->
      count(reader)

      r =
        try do
          :ets.tab2list(t)
        rescue
          ArgumentError -> :private
        end

      send(me, {:r, r})
    end)

    count(n)
    :ets.setopts(t, {:protection, :public})
    count(n)
    :ets.insert(t, {1})
    receive do: ({:r, r} -> r)
  end

  @doc "What :lists functions with effects make of something that is no list."
  def lists([]), do: []
  def lists([{which, arg} | calls]), do: [list(which, arg) | lists(calls)]

  defp list(which, arg) do
    r =
      try do
        case which do
          :foreach -> :lists.foreach(fn x -> send(self(), {:x, x}) end, arg)
          :foldl -> :lists.foldl(fn x, n -> n + elem(send(self(), {:x, x}), 1) end, 0, arg)
          :map -> :lists.map(fn x -> send(self(), {:x, x}) end, arg)
          :each -> Enum.each(arg, fn x -> send(self(), {:x, x}) end)
        end
      catch
        :error, e -> {:error, e}
      end

    {r, receive(do: ({:x, x} -> x), after: (0 -> :nothing))}
  end

  @doc "Sixteen code points of one pattern."
  def points(string) do
    case string do
      <<a::utf8, _::utf8, _::utf8, _::utf8, _::utf8, _::utf8, _::utf8, h::utf8, _::utf8, _::utf8,
        _::utf8, _::utf8, _::utf8, _::utf8, _::utf8, p::utf8, rest::binary>> ->
        {a, h, p, rest}

      _ ->
        :other
    end
  end
end
