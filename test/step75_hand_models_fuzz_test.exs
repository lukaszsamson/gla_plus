defmodule GlaPlus.Step75HandModelsFuzzTest do
  @moduledoc """
  The parts of the model that are written by hand and not translated,
  compared with the BEAM on generated programs. Review round 11 found
  about thirty mistakes in them with probes; reading (round 10) had
  found five. These are the probes as generators:

    * a gen_statem whose callbacks return what the request carries:
      lists of actions made of timeouts of 0 and their cancels, a
      change of state, `next_event`, `postpone` and `{:postpone, false}`;
    * a Registry, unique or with duplicate keys, used by three
      processes: register, unregister, lookup, keys, count,
      update_value, whereis_name;
    * a `:pg` scope: join and leave with one process or a list,
      the members in their order, the groups.

  Every program has one outcome on the BEAM, and the model must have
  that one and no other.

      GLA_FUZZ_HAND=60 GLA_FUZZ_SEED=7 mix test test/step75_hand_models_fuzz_test.exs
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 3_600_000

  @helpers ~S"""
    defmodule Am do
      @behaviour :gen_statem
      def callback_mode, do: :handle_event_function
      def init(_), do: {:ok, :a, []}

      def handle_event({:call, from}, :get, s, log),
        do: {:keep_state_and_data, [{:reply, from, {s, Enum.reverse(log)}}]}

      def handle_event(_type, {:stay, actions}, _s, _log), do: {:keep_state_and_data, actions}
      def handle_event(_type, {:goto, s, actions}, _s, log), do: {:next_state, s, log, actions}
      def handle_event(type, content, s, log), do: {:keep_state, [{s, type, content} | log]}
    end

    def rop({:reg, k, v}) do
      case Registry.register(:fz_r, k, v) do
        {:ok, _} -> :ok
        {:error, {:already_registered, _}} -> :taken
      end
    end

    def rop({:unreg, k}), do: Registry.unregister(:fz_r, k)
    def rop({:lookup, k}), do: for({_, v} <- Registry.lookup(:fz_r, k), do: v)
    def rop(:keys), do: Registry.keys(:fz_r, self())
    def rop(:count), do: Registry.count(:fz_r)

    def rop({:upd, k}) do
      Registry.update_value(:fz_r, k, &(&1 + 10))
    rescue
      ArgumentError -> :badarg
    end

    def rop({:whereis, k}) do
      is_pid(Registry.whereis_name({:fz_r, k}))
    rescue
      ArgumentError -> :badarg
    end

    def rhelper(parent) do
      receive do
        {:run, cmd} ->
          send(parent, {:ran, rop(cmd)})
          rhelper(parent)
      end
    end

    def rask(pid, cmd) do
      send(pid, {:run, cmd})

      receive do
        {:ran, r} -> r
      end
    end

    def idle do
      receive do
        :never -> :ok
      end
    end

    def members(group, all), do: Enum.map(:pg.get_members(:fz_pg, group), &index(&1, all, 0))
    defp index(x, [x | _], i), do: i
    defp index(x, [_ | t], i), do: index(x, t, i + 1)
  """

  defp seed! do
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "20261130")
    :rand.seed(:exsss, {seed, seed, seed})
  end

  defp count, do: String.to_integer(System.get_env("GLA_FUZZ_HAND") || "8")

  defp check(programs, opts) do
    programs = Enum.uniq(programs)

    bad =
      for p <- programs,
          r = hd(Fuzz.Proc.compare([p], [helpers: @helpers] ++ opts)),
          r != :same,
          do: {p, r}

    assert bad == [],
           Enum.map_join(bad, "\n", fn {p, r} -> "#{p}   #{inspect(r, limit: 80)}" end)
  end

  # ---- gen_statem: actions -------------------------------------------

  defp action(depth) do
    simple = [
      "{:state_timeout, 0, :s#{:rand.uniform(2)}}",
      "{:state_timeout, 0, :s#{:rand.uniform(2)}}",
      "{{:timeout, :n#{:rand.uniform(2)}}, 0, :x#{:rand.uniform(2)}}",
      "{{:timeout, :n#{:rand.uniform(2)}}, 0, :x#{:rand.uniform(2)}}",
      "{:timeout, 0, :e#{:rand.uniform(2)}}",
      "{:timeout, 0, :e#{:rand.uniform(2)}}",
      "{:state_timeout, :cancel}",
      "{{:timeout, :n#{:rand.uniform(2)}}, :cancel}",
      "{:timeout, :cancel}",
      "{:state_timeout, :infinity, :never}",
      "{:state_timeout, 5000, :late}",
      "{{:timeout, :n#{:rand.uniform(2)}}, 5000, :late}",
      "{:next_event, :internal, :mark#{:rand.uniform(2)}}",
      "{:postpone, false}"
    ]

    if depth > 0 and :rand.uniform(3) == 1,
      do: "{:next_event, :internal, #{result(depth - 1, false)}}",
      else: Enum.random(simple)
  end

  # (an event that is postponed comes back when the state changes: one
  # that changes the state itself, or inserts an event that does, would
  # come back for ever)
  defp result(depth, cast?) do
    actions = for _ <- 1..:rand.uniform(3), do: action(depth)

    case :rand.uniform(3) do
      1 ->
        "{:goto, :#{Enum.random(~w(a b c))}, [#{Enum.join(actions, ", ")}]}"

      2 when cast? ->
        flat = for _ <- 1..:rand.uniform(3), do: action(0)
        "{:stay, [#{Enum.join(Enum.shuffle([":postpone" | flat]), ", ")}]}"

      _ ->
        "{:stay, [#{Enum.join(actions, ", ")}]}"
    end
  end

  defp statem_program do
    casts = for _ <- 1..(1 + :rand.uniform(3)), do: "  :gen_statem.cast(s, #{result(2, true)})"

    "isolated(fn ->\n  {:ok, s} = :gen_statem.start_link(Am, [], [])\n#{Enum.join(casts, "\n")}\n  :gen_statem.call(s, :get)\nend)\n"
  end

  test "gen_statem: generated lists of actions (timeouts of 0, cancels, next_event, postpone)" do
    seed!()
    check(for(_ <- 1..(3 * count()), do: statem_program()), [])
  end

  # ---- Registry -------------------------------------------------------

  defp registry_program do
    kind = Enum.random([:unique, :duplicate])
    keys = [:a, :b, :c]

    {lines, _held} =
      Enum.map_reduce(1..(3 + :rand.uniform(6)), %{}, fn i, held ->
        actor = Enum.random([:me, :h1, :h2])
        mine = Map.get(held, actor, [])

        # (the same key twice by one process in a :duplicate registry is
        # not modelled: the generator does not ask for it)
        free = if kind == :duplicate, do: keys -- mine, else: keys

        cmd =
          Enum.random(
            for(k <- free, _ <- 1..2, do: {:reg, k, i}) ++
              for(k <- keys, do: {:unreg, k}) ++
              for(k <- keys, do: {:lookup, k}) ++
              for(k <- keys, do: {:upd, k}) ++
              for(k <- keys, do: {:whereis, k}) ++ [:keys, :keys, :count]
          )

        held =
          case cmd do
            {:reg, k, _} -> Map.put(held, actor, Enum.uniq([k | mine]))
            {:unreg, k} -> Map.put(held, actor, mine -- [k])
            _ -> held
          end

        call =
          if actor == :me,
            do: "rop(#{inspect(cmd)})",
            else: "rask(#{actor}, #{inspect(cmd)})"

        {"  r#{i} = #{call}", held}
      end)

    n = length(lines)

    """
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: #{inspect(kind)}, name: :fz_r)
      me = self()
      h1 = spawn_link(fn -> rhelper(me) end)
      h2 = spawn_link(fn -> rhelper(me) end)
    #{Enum.join(lines, "\n")}
      {#{Enum.map_join(1..n, ", ", &"r#{&1}")}, rop({:lookup, :a}), rop({:lookup, :b}), rop({:lookup, :c}), rop(:count)}
    end)
    """
  end

  test "Registry: generated sequences of operations by three processes" do
    seed!()
    check(for(_ <- 1..(2 * count()), do: registry_program()), spawns: 6)
  end

  # ---- :pg ------------------------------------------------------------

  defp pg_program do
    procs = ~w(p1 p2 p3 me)a

    {lines, _in} =
      Enum.map_reduce(1..(3 + :rand.uniform(5)), %{g: [], h: []}, fn i, members ->
        group = Enum.random([:g, :h])
        inside = members[group]
        outside = procs -- inside

        options =
          [{:members, group}, {:leave, group, Enum.take_random(procs, :rand.uniform(2))}] ++
            if(outside == [],
              do: [],
              else: [
                {:join, group, Enum.take_random(outside, 1)},
                {:join, group, Enum.take_random(outside, :rand.uniform(length(outside)))}
              ]
            )

        case Enum.random(options) do
          {:members, group} ->
            {"  r#{i} = members(#{inspect(group)}, all)", members}

          {kind, group, who} ->
            arg = if length(who) == 1 and :rand.uniform(2) == 1, do: hd(who), else: who
            code = arg |> inspect() |> String.replace(":", "")

            members =
              if kind == :join,
                do: %{members | group => who ++ inside},
                else: %{members | group => inside -- who}

            {"  r#{i} = :pg.#{kind}(:fz_pg, #{inspect(group)}, #{code})", members}
        end
      end)

    n = length(lines)

    """
    isolated(fn ->
      {:ok, _} = :pg.start_link(:fz_pg)
      me = self()
      [p1, p2, p3] = for _ <- 1..3, do: spawn_link(fn -> idle() end)
      all = [p1, p2, p3, me]
    #{Enum.join(lines, "\n")}
      {#{Enum.map_join(1..n, ", ", &"r#{&1}")}, members(:g, all), members(:h, all), Enum.sort(:pg.which_groups(:fz_pg))}
    end)
    """
  end

  test ":pg: generated joins and leaves, the members in their order" do
    seed!()
    check(for(_ <- 1..(2 * count()), do: pg_program()), spawns: 6)
  end
end
