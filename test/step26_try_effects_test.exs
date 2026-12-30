defmodule GlaPlus.Step26TryEffectsTest do
  @moduledoc """
  `try` around code with effects: the protected part is cut into steps
  like other code, and the handler runs where the BEAM would run it,
  whether the exception comes from the code or from the effect itself.
  Results are compared with runs on the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Fix.TryFx, Fix.TryFx.Srv, Fix.TryFx.Front]}

  setup_all do
    Loader.compile_file("test/fixtures/tryfx.ex")
    :ok
  end

  defp run(name, opts) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "tryfx_#{name}",
            files: ["test/fixtures/tryfx.ex"],
            bounds: %{max_mailbox: 4, min_int: 0, max_int: 50, max_timer_fires: 0},
            props: "scenarios/results_props.tla",
            observe: true
          },
          Map.new(opts)
        )
      )

    clients = Keyword.keys(opts[:clients])

    results =
      for obs <- r.terminals || [] do
        for c <- clients do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", _] -> :exit
          end
        end
      end

    {r, Enum.sort(results)}
  end

  defp srv(n) do
    {:ok, pid} = GenServer.start(Fix.TryFx.Srv, n)
    pid
  end

  # a function run in a process of its own: its value, or :exit
  defp in_process(fun) do
    {pid, ref} = spawn_monitor(fn -> exit({:returned, fun.()}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:returned, v}} -> v
      {:DOWN, ^ref, :process, ^pid, _} -> :exit
    end
  end

  @tag :full
  test "a call to a server that stops without answering: the exit is caught" do
    assert in_process(fn -> Fix.TryFx.call_stopping(srv(1)) end) == :caught

    {r, results} =
      run("stopping",
        servers: [s1: {Fix.TryFx.Srv, 1}],
        clients: [c1: {Fix.TryFx, :call_stopping, [{:pid, :s1}]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[:caught]]
  end

  test "a call to a server that is gone: caught, or the process ends when the handler is for something else" do
    assert in_process(fn -> Fix.TryFx.call_gone(srv(1)) end) == :caught
    assert in_process(fn -> Fix.TryFx.call_gone_uncaught(srv(1)) end) == :exit

    {r, results} =
      run("gone",
        servers: [s1: {Fix.TryFx.Srv, 1}],
        clients: [c1: {Fix.TryFx, :call_gone, [{:pid, :s1}]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[:caught]]

    {r, _} =
      run("gone_uncaught",
        servers: [s1: {Fix.TryFx.Srv, 1}],
        clients: [c1: {Fix.TryFx, :call_gone_uncaught, [{:pid, :s1}]}]
      )

    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "NoCrash"
  end

  @tag :full
  test "send to a name nobody has" do
    assert in_process(&Fix.TryFx.send_nobody/0) == :badarg
    {r, results} = run("nobody", clients: [c1: {Fix.TryFx, :send_nobody, []}])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[:badarg]]
  end

  @tag :full
  test "a throw after a send and a receive" do
    {r, results} =
      run("throw",
        clients: [
          c1: {Fix.TryFx, :receive_throw, [{:pid, :c2}]},
          c2: {Fix.TryFx, :answerer, [7]}
        ]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{:caught, 7}, :answered]]

    peer = spawn(fn -> Fix.TryFx.answerer(7) end)
    assert in_process(fn -> Fix.TryFx.receive_throw(peer) end) == {:caught, 7}
  end

  @tag :full
  test "after: on both ways out, with its sends in order" do
    for {fail?, n, value, notes} <- [
          {false, 3, :fine, [1, 2, :after]},
          {true, 2, :failed, [1, :after]}
        ] do
      {r, results} =
        run("after_#{fail?}",
          clients: [
            c1: {Fix.TryFx, :with_after, [{:pid, :c2}, fail?]},
            c2: {Fix.TryFx, :notes, [n, []]}
          ]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[value, notes]]

      me = self()
      peer = spawn(fn -> send(me, {:notes, Fix.TryFx.notes(n, [])}) end)
      assert in_process(fn -> Fix.TryFx.with_after(peer, fail?) end) == value
      assert_receive {:notes, ^notes}, 10_000
    end
  end

  @tag :full
  test "an inner handler that does not match leaves it to the outer one" do
    assert in_process(fn -> Fix.TryFx.nested(srv(1)) end) == :outer

    {r, results} =
      run("nested",
        servers: [s1: {Fix.TryFx.Srv, 1}],
        clients: [c1: {Fix.TryFx, :nested, [{:pid, :s1}]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[:outer]]
  end

  @tag :full
  test "a try inside a loop with effects" do
    a = srv(3)
    b = srv(4)
    assert in_process(fn -> Fix.TryFx.stop_then_ask([a, b], a) end) == [:down, 4]

    {r, results} =
      run("each",
        servers: [s1: {Fix.TryFx.Srv, 3}, s2: {Fix.TryFx.Srv, 4}],
        clients: [c1: {Fix.TryFx, :stop_then_ask, [[{:pid, :s1}, {:pid, :s2}], {:pid, :s1}]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[[:down, 4]]]
  end

  @tag :full
  test "an error, an exit and a throw from a closure, after an effect" do
    sink = spawn(fn -> Process.sleep(:infinity) end)
    assert in_process(fn -> Fix.TryFx.raise_after_send(sink) end) == {:rescued, :boom}
    assert in_process(fn -> Fix.TryFx.exit_inside(sink) end) == {:exit, :leaving}
    assert in_process(fn -> Fix.TryFx.each_until(sink, [1, :stop, 2]) end) == :stopped

    for {fun, args, value, notes} <- [
          {:raise_after_send, [], {:rescued, :boom}, [1]},
          {:exit_inside, [], {:exit, :leaving}, [1]},
          {:each_until, [[1, :stop, 2]], :stopped, [1]},
          {:each_until, [[1, 2]], :all, [1, 2]}
        ] do
      {r, results} =
        run("#{fun}_#{length(notes)}",
          clients: [
            c1: {Fix.TryFx, fun, [{:pid, :c2} | args]},
            c2: {Fix.TryFx, :notes, [length(notes), []]}
          ]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[value, notes]]
    end
  end

  @tag :full
  test "link to a process that is gone raises noproc" do
    assert in_process(fn -> Fix.TryFx.link_gone(srv(1)) end) == :noproc

    {r, results} =
      run("link",
        servers: [s1: {Fix.TryFx.Srv, 1}],
        clients: [c1: {Fix.TryFx, :link_gone, [{:pid, :s1}]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[:noproc]]
  end

  @tag :full
  test "a callback that protects its call to another server" do
    {r, results} =
      run("front",
        servers: [bsrv: {Fix.TryFx.Srv, 5}, fsrv: {Fix.TryFx.Front, {:pid, :bsrv}}],
        clients: [c1: {Fix.TryFx.Front, :get_twice, [{:pid, :fsrv}, {:pid, :bsrv}]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    # the stop is in the back server's mailbox before the second request
    assert results == [[{{:ok, 5}, :unavailable}]]

    {:ok, back} = GenServer.start(Fix.TryFx.Srv, 5)
    {:ok, front} = GenServer.start(Fix.TryFx.Front, back)
    assert [in_process(fn -> Fix.TryFx.Front.get_twice(front, back) end)] in results
  end

  @tag :full
  test "a recursive call inside the try" do
    assert in_process(fn -> Fix.TryFx.deep(2) end) == :done
    {r, results} = run("deep", clients: [c1: {Fix.TryFx, :deep, [2]}])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[:done]]
  end
end
