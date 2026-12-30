defmodule GlaPlus.LookupForms do
  @moduledoc """
  Two lookups of names, written in many ways (step 215). `read/1` gets two
  names that one process has in turn, never both at once, and looks both
  up: that it finds a process under both is possible only if the lookups
  are two steps. `wrong/0`: the ways that ran as one step, or not at all,
  before step 215.
  """

  def wrong do
    [
      task_remote: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        Task.await(Task.async(fn -> Enum.map(ns, &__MODULE__.look/1) end), :infinity)
        """
      },
      task_bif: {
        "",
        ~S"""
        Task.await(Task.async(fn -> Enum.map(ns, &Process.whereis/1) end), :infinity)
        """
      },
      task_bound: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        f = fn n -> look(n) end
        Task.await(Task.async(fn -> Enum.map(ns, f) end), :infinity)
        """
      },
      task_bound_local: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        f = &look/1
        Task.await(Task.async(fn -> Enum.map(ns, f) end), :infinity)
        """
      },
      task_fun_ref: {
        ~S"""
        def look(n), do: Process.whereis(n)
        def both, do: Enum.map([:s215_a, :s215_b], &Process.whereis/1)
        """,
        ~S"""
        _ = ns
        Task.await(Task.async(&__MODULE__.both/0), :infinity)
        """
      },
      fn_in_fn_task: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        f = &__MODULE__.look/1
        g = fn n -> f.(n) end
        Task.await(Task.async(fn -> Enum.map(ns, g) end), :infinity)
        """
      },
      filter: {
        ~S"""
        def there?(n), do: Process.whereis(n) != nil
        """,
        ~S"""
        r = Enum.filter(ns, &__MODULE__.there?/1)
        for n <- ns, do: if(n in r, do: self())
        """
      },
      partition: {
        ~S"""
        def id(x), do: x
        def add(n, acc), do: acc ++ [Process.whereis(n)]
        def add3(n, _, acc), do: acc ++ [Process.whereis(n)]
        def here(n), do: Process.whereis(n)
        """,
        ~S"""
        {r, _} = Enum.split_with(ns, &__MODULE__.here/1)
        for n <- ns, do: if(n in r, do: self())
        """
      },
      take_while: {
        ~S"""
        def id(x), do: x
        def add(n, acc), do: acc ++ [Process.whereis(n)]
        def add3(n, _, acc), do: acc ++ [Process.whereis(n)]
        def here(n), do: Process.whereis(n)
        """,
        ~S"""
        r = Enum.take_while(ns, &__MODULE__.here/1)
        for n <- ns, do: if(n in r, do: self())
        """
      },
      stream_map_cap: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        ns |> Stream.map(&__MODULE__.look/1) |> Enum.to_list()
        """
      },
      stream_bif: {
        "",
        ~S"""
        ns |> Stream.map(&Process.whereis/1) |> Enum.to_list()
        """
      },
      try_in_task_f: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        f = &__MODULE__.look/1

        Task.await(
          Task.async(fn ->
            try do
              Enum.map(ns, f)
            rescue
              _ -> [nil, nil]
            end
          end),
          :infinity
        )
        """
      },
      agent_get: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        {:ok, ag} = Agent.start_link(fn -> ns end)
        r = Agent.get(ag, fn s -> Enum.map(s, &__MODULE__.look/1) end)
        Agent.stop(ag)
        r
        """
      },
      agent_update: {
        ~S"""
        def both([a, b]), do: Enum.map([a, b], &Process.whereis/1)
        """,
        ~S"""
        {:ok, ag} = Agent.start_link(fn -> ns end)
        r = Agent.get_and_update(ag, fn s -> {__MODULE__.both(s), s} end)
        Agent.stop(ag)
        r
        """
      },
      agent_gau: {
        ~S"""
        def id(x), do: x
        def add(n, acc), do: acc ++ [Process.whereis(n)]
        def add3(n, _, acc), do: acc ++ [Process.whereis(n)]
        def here(n), do: Process.whereis(n)
        """,
        ~S"""
        {:ok, ag} = Agent.start_link(fn -> ns end)
        r = Agent.get_and_update(ag, fn ns -> {Enum.map(ns, &Process.whereis/1), ns} end)
        Agent.stop(ag)
        r
        """
      },
      capture_mod_var: {
        ~S"""
        def look(n), do: Process.whereis(n)
        def id(x), do: x
        """,
        ~S"""
        m = id(__MODULE__)
        Enum.map(ns, &m.look/1)
        """
      },
      in_map: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        m = %{f: &__MODULE__.look/1}
        Enum.map(ns, m.f)
        """
      },
      calls_from_map: {
        ~S"""
        def id(x), do: x
        """,
        ~S"""
        [a, b] = ns
        m = id(%{f: &Process.whereis/1})
        [m.f.(a), m.f.(b)]
        """
      },
      ref_in_attr: {
        ~S"""
        @f %{look: &Process.whereis/1}
        """,
        ~S"""
        Enum.map(ns, @f.look)
        """
      },
      deep_rec: {
        ~S"""
        def l1([], _), do: []
        def l1([n | t], f), do: [l2(n, f) | l1(t, f)]
        def l2(n, f), do: l3(n, f)
        def l3(n, f), do: l4(n, f)
        def l4(n, f), do: f.(n)
        """,
        ~S"""
        l1(ns, &Process.whereis/1)
        """
      },
      deep_task: {
        ~S"""
        def l1(ns, f), do: l2(ns, f)
        def l2(ns, f), do: l3(ns, f)
        def l3(ns, f), do: Enum.map(ns, f)
        """,
        ~S"""
        f = &Process.whereis/1
        Task.await(Task.async(fn -> l1(ns, f) end), :infinity)
        """
      },
      pdict_rec: {
        ~S"""
        def looks([]), do: []
        def looks([n | t]), do: [Process.get(:f).(n) | looks(t)]
        """,
        ~S"""
        Process.put(:f, &Process.whereis/1)
        looks(ns)
        """
      },
      pdict_getter: {
        ~S"""
        def looks([], _), do: []
        def looks([n | t], get), do: [get.(:f).(n) | looks(t, get)]
        """,
        ~S"""
        Process.put(:f, &Process.whereis/1)
        looks(ns, &Process.get/1)
        """
      },
      pdict_getter_arg: {
        ~S"""
        def lookup, do: Process.get(:f)
        def id(x), do: x
        def looks([], _), do: []
        def looks([n | t], {get} = x), do: [get.().(n) | looks(t, x)]
        """,
        ~S"""
        Process.put(:f, &Process.whereis/1)
        looks(ns, id({&__MODULE__.lookup/0}))
        """
      },
      pdict_getter_fn: {
        ~S"""
        def looks([], _), do: []
        def looks([n | t], get), do: [get.().(n) | looks(t, get)]
        """,
        ~S"""
        Process.put(:f, &Process.whereis/1)
        looks(ns, fn -> Process.get(:f) end)
        """
      },
      pdict_fn: {
        ~S"""
        def id(x), do: x
        """,
        ~S"""
        [a, b] = ns
        Process.put(:f, &Process.whereis/1)

        g =
          id(fn ->
            f = Process.get(:f)
            [f.(a), f.(b)]
          end)

        g.()
        """
      },
      ets_rec: {
        ~S"""
        def looks([], _), do: []

        def looks([n | t], tab) do
          [{_, f}] = :ets.lookup(tab, :f)
          [f.(n) | looks(t, tab)]
        end
        """,
        ~S"""
        tab = :ets.new(:s215t, [:private])
        :ets.insert(tab, {:f, &Process.whereis/1})
        r = looks(ns, tab)
        :ets.delete(tab)
        r
        """
      },
      ets_getter: {
        ~S"""
        def looks([], _, _), do: []

        def looks([n | t], tab, get) do
          [{_, f}] = get.(tab, :f)
          [f.(n) | looks(t, tab, get)]
        end
        """,
        ~S"""
        tab = :ets.new(:s215t, [:private])
        :ets.insert(tab, {:f, &Process.whereis/1})
        r = looks(ns, tab, &:ets.lookup/2)
        :ets.delete(tab)
        r
        """
      },
      tuple_arg: {
        ~S"""
        def looks([], _), do: []
        def looks([n | t], {_, f} = x), do: [f.(n) | looks(t, x)]
        """,
        ~S"""
        f = &Process.whereis/1
        looks(ns, {:x, f})
        """
      },
      tuple_arg_lit: {
        ~S"""
        def looks([], _), do: []
        def looks([n | t], {_, f} = x), do: [f.(n) | looks(t, x)]
        """,
        ~S"""
        looks(ns, {:x, &Process.whereis/1})
        """
      },
      key_arg: {
        ~S"""
        def id(x), do: x
        def looks([], _), do: []

        def looks([n | t], x) do
          [f] = Map.keys(x)
          [f.(n) | looks(t, x)]
        end
        """,
        ~S"""
        looks(ns, %{id(&Process.whereis/1) => 1})
        """
      },
      improper_arg: {
        ~S"""
        def id(x), do: x
        def looks([], _), do: []
        def looks([n | t], [_ | f] = x), do: [f.(n) | looks(t, x)]
        """,
        ~S"""
        looks(ns, [1 | id(&Process.whereis/1)])
        """
      },
      capture_enum_map: {
        ~S"""
        def id(x), do: x
        """,
        ~S"""
        m = id(&Enum.map/2)
        m.(ns, id(&Process.whereis/1))
        """
      },
      capture_takes_fun: {
        ~S"""
        def looks(f), do: [f.(:s215_a), f.(:s215_b)]
        """,
        ~S"""
        _ = ns
        hd(Enum.map([&Process.whereis/1], &__MODULE__.looks/1))
        """
      },
      capture_takes_fun2: {
        ~S"""
        def looks(f), do: Enum.map([:s215_a, :s215_b], f)
        def id(x), do: x
        """,
        ~S"""
        _ = ns
        g = id(&__MODULE__.looks/1)
        g.(&Process.whereis/1)
        """
      },
      list_of_funs: {
        ~S"""
        def call(f), do: f.()
        def a, do: Process.whereis(:s215_a)
        def b, do: Process.whereis(:s215_b)
        """,
        ~S"""
        _ = ns
        Enum.map([&__MODULE__.a/0, &__MODULE__.b/0], &__MODULE__.call/1)
        """
      },
      apply_rec_f: {
        ~S"""
        def id(x), do: x
        def looks([], _), do: []
        def looks([n | t], f), do: [f.(n) | looks(t, f)]
        def mfa, do: {__MODULE__, :looks, []}
        """,
        ~S"""
        {m, g, _} = id(mfa())
        apply(m, g, id([ns, id(&Process.whereis/1)]))
        """
      },
      apply_mod_rec_f: {
        ~S"""
        def id(x), do: x
        def looks([], _), do: []
        def looks([n | t], f), do: [f.(n) | looks(t, f)]
        """,
        ~S"""
        m = id(__MODULE__)
        m.looks(ns, id(&Process.whereis/1))
        """
      },
      map_new_in_fn: {
        ~S"""
        def id(x), do: x
        """,
        ~S"""
        f = id(fn n -> {n, Process.whereis(n)} end)
        m = Task.await(Task.async(fn -> Map.new(ns, f) end), :infinity)
        Enum.map(ns, &Map.fetch!(m, &1))
        """
      },
      get_in_funs: {
        ~S"""
        def g(:get, d, next) do
          _ = d
          next.([Process.whereis(:s215_a), Process.whereis(:s215_b)])
        end
        """,
        ~S"""
        _ = ns
        get_in(%{}, [&__MODULE__.g/3])
        """
      },
      get_in_two: {
        ~S"""
        def a(:get, d, next), do: next.([Process.whereis(:s215_a) | d])
        def b(:get, d, next), do: next.([Process.whereis(:s215_b) | d])
        """,
        ~S"""
        _ = ns
        Enum.reverse(get_in([], [&__MODULE__.a/3, &__MODULE__.b/3]))
        """
      },
      access_fun: {
        ~S"""
        def id(x), do: x
        def add(n, acc), do: acc ++ [Process.whereis(n)]
        def add3(n, _, acc), do: acc ++ [Process.whereis(n)]
        def here(n), do: Process.whereis(n)
        """,
        ~S"""
        get_in(ns, [
          fn :get, d, next -> Enum.map(d, next) end,
          fn :get, d, next -> next.(here(d)) end
        ])
        """
      },
      fun_in_fun_ret: {
        ~S"""
        def mk(1), do: fn -> mk(0) end
        def mk(0), do: &Process.whereis/1
        """,
        ~S"""
        Enum.map(ns, fn n -> mk(1).().(n) end)
        """
      },
      stream_repeat: {
        ~S"""
        def n do
          i = Process.get(:i, 0)
          Process.put(:i, i + 1)
          Process.whereis(if(i == 0, do: :s215_a, else: :s215_b))
        end
        """,
        ~S"""
        _ = ns
        Enum.take(Stream.repeatedly(&__MODULE__.n/0), 2)
        """
      },
      stream_resource: {
        ~S"""
        def next([]), do: {:halt, []}
        def next([n | t]), do: {[Process.whereis(n)], t}
        def stop(_), do: :ok
        """,
        ~S"""
        Enum.to_list(Stream.resource(fn -> ns end, &__MODULE__.next/1, &__MODULE__.stop/1))
        """
      },
      stream_unfold: {
        ~S"""
        def next([]), do: nil
        def next([n | t]), do: {Process.whereis(n), t}
        """,
        ~S"""
        Enum.to_list(Stream.unfold(ns, &__MODULE__.next/1))
        """
      },
      stream_f_param: {
        ~S"""
        def s(ns, f), do: Stream.map(ns, f)
        def id(x), do: x
        """,
        ~S"""
        Enum.to_list(s(ns, id(&Process.whereis/1)))
        """
      },
      stream_in_task: {
        "",
        ~S"""
        Task.await(
          Task.async(fn -> ns |> Stream.map(&Process.whereis/1) |> Enum.to_list() end),
          :infinity
        )
        """
      },
      stream_f_for: {
        ~S"""
        def s(ns, f), do: Stream.map(ns, f)
        def id(x), do: x
        """,
        ~S"""
        for p <- s(ns, id(&Process.whereis/1)), do: p
        """
      },
      async_stream: {
        ~S"""
        def both(ns), do: Enum.map(ns, &Process.whereis/1)
        """,
        ~S"""
        [{:ok, r}] =
          Enum.to_list(
            Task.async_stream([ns], &__MODULE__.both/1,
              timeout: :infinity,
              max_concurrency: 2
            )
          )

        r
        """
      },
      sort_cmp: {
        ~S"""
        def c(a, b) do
          Process.put(:r, Enum.map([:s215_a, :s215_b], &Process.whereis/1))
          a <= b
        end
        """,
        ~S"""
        _ = Enum.sort(ns, &__MODULE__.c/2)
        Process.get(:r)
        """
      },
      update_with: {
        ~S"""
        def g(_), do: Enum.map([:s215_a, :s215_b], &Process.whereis/1)
        """,
        ~S"""
        _ = ns
        :maps.update_with(:k, &__MODULE__.g/1, %{k: 1}).k
        """
      },
      merge_with: {
        ~S"""
        def g(_, _, _), do: Enum.map([:s215_a, :s215_b], &Process.whereis/1)
        """,
        ~S"""
        _ = ns
        Map.merge(%{k: 1}, %{k: 2}, &__MODULE__.g/3).k
        """
      },
      rec_remote: {
        ~S"""
        def looks([]), do: []

        def looks([n | t]),
          do: [Process.whereis(n) | hd(Enum.map([t], &__MODULE__.looks/1))]
        """,
        ~S"""
        looks(ns)
        """
      },
      try_rec_in_fn: {
        ~S"""
        def id(x), do: x
        """,
        ~S"""
        f =
          id(fn n ->
            try do
              Process.whereis(n)
            catch
              _, _ -> nil
            end
          end)

        Task.await(Task.async(fn -> Enum.map(ns, f) end), :infinity)
        """
      }
    ]
  end

  def right do
    [
      inline_fn: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        Enum.map(ns, fn n -> look(n) end)
        """
      },
      remote_capture: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        Enum.map(ns, &__MODULE__.look/1)
        """
      },
      bound_fn: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        f = fn n -> look(n) end
        Enum.map(ns, f)
        """
      },
      spawn3: {
        ~S"""
        def look(n), do: Process.whereis(n)
        def both(p, ns), do: send(p, {:r, Enum.map(ns, &__MODULE__.look/1)})
        """,
        ~S"""
        spawn(__MODULE__, :both, [self(), ns])

        receive do
          {:r, r} -> r
        end
        """
      },
      apply2: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        [a, b] = ns
        f = &__MODULE__.look/1
        [apply(f, [a]), apply(f, [b])]
        """
      },
      apply3: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        [a, b] = ns
        [apply(__MODULE__, :look, [a]), apply(__MODULE__, :look, [b])]
        """
      },
      function_capture: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        Enum.map(ns, Function.capture(__MODULE__, :look, 1))
        """
      },
      default_arg: {
        ~S"""
        def look(n), do: Process.whereis(n)
        def looks(ns, f \\ &Process.whereis/1), do: Enum.map(ns, f)
        """,
        ~S"""
        looks(ns)
        """
      },
      curried: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        f = fn m -> fn n -> m.look(n) end end
        Enum.map(ns, f.(__MODULE__))
        """
      },
      comprehension: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        for n <- ns, do: look(n)
        """
      },
      rec: {
        ~S"""
        def looks([]), do: []
        def looks([n | t]), do: [Process.whereis(n) | looks(t)]
        """,
        ~S"""
        looks(ns)
        """
      },
      rec_hof: {
        ~S"""
        def looks([], _), do: []
        def looks([n | t], f), do: [f.(n) | looks(t, f)]
        """,
        ~S"""
        looks(ns, &Process.whereis/1)
        """
      },
      try_pair: {
        "",
        ~S"""
        [a, b] = ns

        try do
          [Process.whereis(a), Process.whereis(b)]
        rescue
          _ -> [nil, nil]
        end
        """
      },
      try_in_fn: {
        ~S"""
        def safe(n) do
          Process.whereis(n)
        rescue
          _ -> nil
        end
        """,
        ~S"""
        Enum.map(ns, &__MODULE__.safe/1)
        """
      },
      from_message: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        send(self(), {:f, &__MODULE__.look/1})

        f =
          receive do
            {:f, f} -> f
          end

        Enum.map(ns, f)
        """
      },
      from_pdict: {
        ~S"""
        def look(n), do: Process.whereis(n)
        """,
        ~S"""
        Process.put(:f, &__MODULE__.look/1)
        Enum.map(ns, Process.get(:f))
        """
      }
    ]
  end

  def module(name), do: Module.concat(Fix.Step215, Macro.camelize(to_string(name)))

  @doc "The module of one form: `run/0` is the check's client."
  def source(name, {helpers, body}) do
    """
    defmodule #{inspect(module(name))} do
      #{helpers}
      def read(ns) do
        #{body}
      end

      def run do
        me = self()
        holder = spawn(fn -> receive do :stop -> :ok end end)
        Process.register(holder, :s215_a)

        spawn(fn ->
          Process.unregister(:s215_a)
          Process.register(holder, :s215_b)
          Process.unregister(:s215_b)
          Process.register(holder, :s215_a)
          send(me, :moved)
        end)

        [x, y] = read([:s215_a, :s215_b])
        if is_pid(x) and is_pid(y), do: exit(:found_under_both)
        receive do :moved -> :ok end
        send(holder, :stop)
        :ok
      end
    end
    """
  end
end
