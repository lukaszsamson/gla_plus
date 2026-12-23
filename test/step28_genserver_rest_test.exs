defmodule GlaPlus.Step28GenServerRestTest do
  @moduledoc """
  The rest of the GenServer protocol: `{:continue, _}`, the idle timeout a
  callback returns, `terminate/2`, call timeouts, the process dictionary.
  Results are compared with runs on the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.Rest.{Cont, Idle, Term, BadTerm, Slow, Dict, DictSrv}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Cont, Idle, Term, BadTerm, Slow, Dict, DictSrv]}

  setup_all do
    Loader.compile_file("test/fixtures/gs_rest.ex")
    :ok
  end

  defp run(name, opts) do
    bounds =
      Map.merge(
        %{max_mailbox: 4, min_int: 0, max_int: 200, max_timer_fires: 0},
        Map.new(opts[:bounds] || [])
      )

    r =
      Check.run(
        Map.merge(
          %{
            name: "rest_#{name}",
            files: ["test/fixtures/gs_rest.ex"],
            props: "scenarios/results_props.tla",
            observe: true
          },
          opts |> Map.new() |> Map.put(:bounds, bounds)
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

  defp start(mod, arg) do
    {:ok, pid} = GenServer.start(mod, arg)
    pid
  end

  describe "handle_continue" do
    @tag :full
    test "after init, before the first request" do
      assert Cont.first_log(start(Cont, self())) == [:init, :loaded]

      {r, results} =
        run("cont_init",
          servers: [s1: {Cont, {:pid, :c1}}],
          clients: [c1: {Cont, :first_log, [{:pid, :s1}]}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[[:init, :loaded]]]
    end

    test "after a reply, before the next request" do
      expected = [:init, :loaded, :work, :after_reply]
      assert Cont.work_then_log(start(Cont, self())) == expected

      {r, results} =
        run("cont_reply",
          servers: [s1: {Cont, {:pid, :c1}}],
          clients: [c1: {Cont, :work_then_log, [{:pid, :s1}]}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[expected]]
    end

    @tag :full
    test "a continue that continues, with a message already waiting" do
      expected = [:init, :loaded, :cast, :first, :after_reply, :ping]
      assert Cont.cast_ping_log(start(Cont, self())) == expected

      {r, results} =
        run("cont_chain",
          servers: [s1: {Cont, {:pid, :c1}}],
          clients: [c1: {Cont, :cast_ping_log, [{:pid, :s1}]}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[expected]]
    end

    @tag :full
    test "effects in it, and a stop from it" do
      assert Cont.tell(start(Cont, self())) == :continued
      assert Cont.stop_by_continue(start(Cont, self())) == :normal

      {r, results} =
        run("cont_tell",
          servers: [s1: {Cont, {:pid, :c1}}],
          clients: [c1: {Cont, :tell, [{:pid, :s1}]}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[:continued]]

      {r, results} =
        run("cont_stop",
          servers: [s1: {Cont, {:pid, :c1}}],
          clients: [c1: {Cont, :stop_by_continue, [{:pid, :s1}]}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[:normal]]
    end
  end

  describe "the timeout a callback returns" do
    @tag :full
    test "fires when nothing arrives" do
      start(Idle, self())
      assert Idle.wait_idle() == {:idle, 0}

      {r, results} =
        run("idle",
          servers: [s1: {Idle, {:pid, :c1}}],
          clients: [c1: {Idle, :wait_idle, []}],
          timer_budgets: %{idle: 1}
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[{:idle, 0}]]
    end

    @tag :full
    test "a message before it starts it again; within the budget both orders are seen" do
      {r, results} =
        run("idle_bump",
          servers: [s1: {Idle, {:pid, :c1}}],
          clients: [c1: {Idle, :bump_then_wait, [{:pid, :s1}]}],
          timer_budgets: %{idle: 1}
        )

      assert r.kind == :pass, Check.format(r)
      # the timeout before the cast (then the budget is used up) or after
      assert results == [[{:idle, 0}], [{:idle, 1}]]
      refute r.exhaustive

      srv = start(Idle, self())
      assert [Idle.bump_then_wait(srv)] in results
    end

    test "held at zero it never fires, and the result says so" do
      {r, _} =
        run("idle_never",
          servers: [s1: {Idle, {:pid, :c1}}],
          clients: [c1: {Idle, :wait_idle, []}],
          timer_budgets: %{idle: 0}
        )

      assert r.kind == :counterexample, Check.format(r)
      assert Enum.any?(r.assumptions, &(&1 =~ "idle timeout a callback returns never fires"))
    end
  end

  describe "terminate/2" do
    # what the client sees, and the reason the server ends with (if it does)
    for {fun, value, ends} <- [
          {:stop_by_call, {:terminated, :normal, 101}, []},
          {:stop_by_cast, {:terminated, :shutdown, 0}, []},
          {:crash, {:terminated, :error, 0}, [s1: {{:crashed, 0}, []}]},
          {:leave, {:exit, {:terminated, :leaving, 0}}, [s1: :leaving]},
          {:thrown, :thrown, []}
        ] do
      @tag :full
      test "#{fun}" do
        fun = unquote(fun)
        value = unquote(Macro.escape(value))
        ends = unquote(Macro.escape(ends))
        srv = start(Term, self())
        assert apply(Term, fun, [srv]) == value

        {r, results} =
          run("term_#{fun}",
            servers: [s1: {Term, {:pid, :c1}}],
            clients: [c1: {Term, fun, [{:pid, :s1}]}],
            expect_exit: ends
          )

        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert results == [[value]]
      end
    end

    @tag :full
    test "a terminate/2 that fails decides the exit reason" do
      assert BadTerm.stop(start(BadTerm, nil)) == :terminate_failed

      {r, results} =
        run("term_bad",
          servers: [s1: {BadTerm, nil}],
          clients: [c1: {BadTerm, :stop, [{:pid, :s1}]}],
          expect_exit: [s1: :terminate_failed]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[:terminate_failed]]
    end
  end

  describe "GenServer.call with a timeout" do
    @tag :full
    test "without the bound every call waits: here that is a deadlock" do
      {r, _} =
        run("call_wait",
          servers: [s1: {Slow, 0}],
          clients: [c1: {Slow, :bump_with_timeout, [{:pid, :s1}]}]
        )

      assert r.kind == :counterexample, Check.format(r)
    end

    @tag :full
    test "with it: the caller gives up, the request is carried out, the late answer is dropped" do
      assert Slow.bump_with_timeout(start(Slow, 0)) == {:timeout, 1, :none}

      {r, results} =
        run("call_timeout",
          servers: [s1: {Slow, 0}],
          clients: [c1: {Slow, :bump_with_timeout, [{:pid, :s1}]}],
          bounds: %{max_call_timeouts: 1}
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[{:timeout, 1, :none}]]
    end

    @tag :full
    test "answer or timeout, whichever comes first" do
      {r, results} =
        run("call_race",
          servers: [s1: {Slow, 0}],
          clients: [c1: {Slow, :bump_with_timeout, [{:pid, :s1}]}, c2: {Slow, :go, [{:pid, :s1}]}],
          bounds: %{max_call_timeouts: 1}
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[{1, 1, :none}, :ok], [{:timeout, 1, :none}, :ok]]
    end

    @tag :full
    test "nobody catches it: the caller ends with {:timeout, {GenServer, :call, _}}" do
      {r, _} =
        run("call_uncaught",
          servers: [s1: {Slow, 0}],
          clients: [c1: {Slow, :bump_uncaught, [{:pid, :s1}]}],
          bounds: %{max_call_timeouts: 1}
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "NoCrash"
      assert Check.format(r) =~ "timeout"
    end

    @tag :full
    test "the budget used up while a call still waits: the pass says so" do
      {r, _} =
        run("call_cut",
          servers: [s1: {Slow, 0}],
          clients: [
            c1: {Slow, :bump_with_timeout, [{:pid, :s1}]},
            c2: {Slow, :bump_with_timeout, [{:pid, :s1}]}
          ],
          bounds: %{max_call_timeouts: 1}
        )

      refute r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  describe "the process dictionary" do
    @tag :full
    test "put, get, delete in both spellings" do
      {r, results} =
        run("dict", clients: [c1: {Dict, :put_get, []}, c2: {Dict, :erlang_forms, []}])

      assert r.kind == :pass and r.exhaustive, Check.format(r)

      mine = fn fun ->
        Task.await(Task.async(fn -> apply(Dict, fun, []) end))
      end

      assert results == [[mine.(:put_get), mine.(:erlang_forms)]]
    end

    @tag :full
    test "one per process" do
      {r, results} =
        run("dict_mine",
          clients: [c1: {Dict, :mine, [{:pid, :c2}, 1]}, c2: {Dict, :mine, [{:pid, :c1}, 2]}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[1, 2]]
    end

    @tag :full
    test "kept between the callbacks of a server" do
      assert DictSrv.twice(start(DictSrv, nil)) == {1, 2}

      {r, results} =
        run("dict_srv",
          servers: [s1: {DictSrv, nil}],
          clients: [c1: {DictSrv, :twice, [{:pid, :s1}]}]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[{1, 2}]]
    end
  end
end
