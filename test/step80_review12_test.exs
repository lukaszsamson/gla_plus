defmodule GlaPlus.Step80Review12Test do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Fuzz}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  test "TLC probe names are ordinary user atoms" do
    run = fn fun, args ->
      Check.run(%{
        name: "r12_marker_#{fun}",
        files: ["test/fixtures/review12.ex"],
        clients: [c1: {Fix.Review12, fun, args}],
        allow_crash: true,
        checks: [:one_outcome]
      })
    end

    r = run.(:id, [:GLA_TIMER_CUT])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    r = run.(:stop, [])
    assert r.kind == :inconclusive and r.reason =~ "vacuous", Check.format(r)
    r = run.(:new_table, [])
    assert [%{c1: {:ok, {:ets, "c1", 0}}}] = r.terminals
  end

  @tag :full
  test "ordered and exact keys, ETS body errors and continuations" do
    exprs = [
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, {1, :a}); :ets.insert(t, {1.0, :b}); {:ets.lookup(t, 1), :ets.take(t, 1)}|,
      ~S|t = :ets.new(:t, [:bag]); :ets.insert(t, [{:k, 2}, {:k}]); :ets.lookup_element(t, :k, 2)|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:k, :foo}); :ets.select(t, [{{:_, :"$1"}, [], [{:element, 1, :"$1"}]}])|,
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{1}, {2}, {3}]); {_, c} = :ets.select(t, [{:_, [], [:"$_"]}], 1); :ets.delete(t); :ets.select(c)|,
      ~S|t = :ets.new(:t, [{:heir, self(), 1}, {:heir, :none}]); :ets.setopts(t, [{:heir, self(), :ok}]); :ets.info(t, :heir) == self()|,
      ~S|Map.keys(v(%{2 => :b, 1.5 => :f, 1 => :a}))|,
      ~S"v([1 | :a]) < v([1.0 | :b])"
    ]

    assert Fuzz.compare(exprs,
             helpers: "  def v(x), do: Process.get(:absent, x)",
             scenario: %{floats: :fractions}
           ) ==
             List.duplicate(:same, length(exprs))
  end

  @tag :full
  test "OTP and Elixir argument checks and callback results" do
    exprs = [
      ~S|Enum.map(v([1]), v(:not_a_function))|,
      ~S|Enum.reduce_while(v([1]), 0, fn _, _ -> {:suspend, 2} end)|,
      ~S|String.pad_leading(v("a"), 4, ["x", "yz"])|,
      ~S|Module.concat(v(Foo), v(Bar)) == Foo.Bar|,
      ~S|:global.set_lock({:r, self()}, [], v(-1))|,
      ~S|:maps.to_list(:maps.iterator(v(%{a: 1}), :ordered))|,
      ~S|:maps.next(:maps.iterator(v(%{1 => :a, 2 => :b}), :ordered))|,
      ~S|:binary.replace(v("abc"), "b", fn x -> x <> x end)|,
      ~S|:atomics.compare_exchange(:atomics.new(1, []), 1, 1, :bad)|,
      ~S|:counters.get(:atomics.new(1, []), 1)|,
      ~S|elem(:counters.new(1, [:write_concurrency]), 0)|,
      ~S|<<v(-1)::32-little-signed>>|,
      ~S|System.convert_time_unit(v(5), :nanosecond, :nanosecond)|
    ]

    assert Fuzz.compare(exprs, helpers: "  def v(x), do: Process.get(:absent, x)") ==
             List.duplicate(:same, length(exprs))
  end

  @tag :full
  test "a second cancellation leaves the asynchronous acknowledgement pending" do
    r =
      Check.run(%{
        name: "r12_cancel",
        files: ["test/fixtures/review12.ex"],
        clients: [c1: {Fix.Review12, :cancel, []}],
        keep_alive: [:c1],
        clock: :quiet,
        bounds: %{max_int: 20, max_timer_fires: 0},
        finally: [{Fix.Review12, :got_ack}],
        checks: [:one_outcome]
      })

    assert r.kind == :pass, Check.format(r)
    assert r.terminals == [%{c1: {:ok, false}}]
  end

  @servers ~S"""
  defmodule Server do
    use GenServer
    def init(:ignore), do: :ignore
    def init(p), do: {:ok, p}
    def handle_call(:timeout, _, p) do
      send(self(), :queued)
      {:reply, :ok, p, {:timeout, 0, :tick}}
    end
    def handle_call(:tag, {_, tag}, p), do: {:reply, is_reference(tag), p}
    def handle_call(:keep, from, _), do: {:reply, :ok, from}
    def handle_call(:repeat, _, from) do
      GenServer.reply(from, :again)
      {:reply, :ok, from}
    end
    def handle_info(msg, p), do: (send(p, msg); {:noreply, p})
  end
  """

  # A gen_server callback may return `{:timeout, time, message}` from OTP
  # 28; on OTP 27 it is a bad return value. The model follows the OTP it
  # runs on, so this is the same program with two results.
  @tag :full
  test "an immediate custom timeout precedes queued info" do
    src =
      "isolated(fn -> {:ok, p} = GenServer.start_link(Server, self()); " <>
        "GenServer.call(p, :timeout); receive do m -> m end end)"

    assert Fuzz.Proc.compare([src], helpers: @servers) == [:same]
  end

  @tag :full
  test "calls end their aliases" do
    for expr <- [
          "{GenServer.call(p, :tag, :infinity), GenServer.call(p, :tag, 100)}",
          "GenServer.call(p, :keep); GenServer.call(p, :repeat); receive do _ -> :late after 0 -> :empty end"
        ] do
      src = "isolated(fn -> {:ok, p} = GenServer.start_link(Server, self()); #{expr} end)"
      assert Fuzz.Proc.compare([src], helpers: @servers) == [:same]
    end
  end

  @tag :full
  test "an invalid state-machine action preserves the earlier reply and the new state" do
    helpers = ~S"""
    defmodule Machine do
      def callback_mode, do: :handle_event_function
      def init(p), do: {:ok, :ready, p}
      def handle_event({:call, from}, :go, :ready, p) do
        {:next_state, :done, {p, :changed}, [{:reply, from, :ok}, {:next_event, :bogus, 1}]}
      end
      def terminate(_, state, {p, data}), do: send(p, {state, data})
    end
    """

    src = """
    isolated(fn ->
      {:ok, p} = :gen_statem.start(Machine, self(), [])
      reply = :gen_statem.call(p, :go)
      {reply, receive do m -> m end}
    end)
    """

    assert Fuzz.Proc.compare([src], helpers: helpers) == [:same]
  end

  test "Registry updates only the key table and unregisters a failed via start" do
    for registry <- [:model, :source] do
      src = """
      isolated(fn ->
        {:ok, _} = Registry.start_link(keys: :unique, name: :r12)
        :ignore = GenServer.start(Server, :ignore, name: {:via, Registry, {:r12, :failed}})
        failed = Registry.lookup(:r12, :failed)
        Registry.register(:r12, :key, 1)
        Registry.update_value(:r12, :key, fn _ -> Registry.unregister(:r12, :key); 2 end)
        {failed, Registry.values(:r12, :key, self()), Registry.keys(:r12, self())}
      end)
      """

      assert Fuzz.Proc.compare([src], helpers: @servers, registry: registry, spawns: 6) == [:same]
    end
  end
end
