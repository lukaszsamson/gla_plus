defmodule GlaPlus.Step35SysLoopTest do
  @moduledoc """
  A process loop that speaks the `sys` protocol: cowboy's `cowboy_loop`
  (2.14.0), unmodified, with OTP's own `sys` and `gen` translated from
  their source. A client suspends the loop, looks at its state, resumes
  it and stops it. Compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :upstream
  @moduletag :capture_log
  @moduletag timeout: 1_800_000
  @compile {:no_warn_undefined, [Fix.CowLoop, Fix.CowHandler, :cowboy_loop, :gla_lc]}

  setup_all do
    ebin = Upstream.erl_ebin(:cowboy, ["src/cowboy_loop.erl", "src/cowboy_handler.erl"])
    Loader.compile_file("test/fixtures/cowloop.ex")
    {:ok, ebin: ebin}
  end

  defp run(name, ebin, clients, opts \\ []) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "cowloop_#{name}",
            files: ["test/fixtures/cowloop.ex"],
            ebin: [ebin],
            # (sys and gen are OTP's own, available to every scenario)
            modules: [:cowboy_loop, :cowboy_handler],
            clients: clients,
            bounds: %{max_mailbox: 6, min_int: 0, max_int: 50, max_timer_fires: 0},
            props: "scenarios/results_props.tla",
            observe: true
          },
          Map.new(opts)
        )
      )

    results =
      for obs <- r.terminals || [] do
        for {c, _} <- clients do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", reason] -> {:exit, Value.to_elixir(reason)}
          end
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  defp on_beam(fun) do
    me = self()
    loop = spawn(fn -> send(me, {:loop, Fix.CowLoop.run(me)}) end)
    value = apply(Fix.CowLoop, fun, [loop])
    assert_receive {:loop, ended}, 10_000
    {ended, value}
  end

  test "suspend, a message that waits, get_state, resume, stop", %{ebin: ebin} do
    {ended, value} = on_beam(:suspend_and_resume)
    assert value == {1, 1, 3, {:stop, 3}}

    {r, results} =
      run("suspend", ebin,
        c1: {Fix.CowLoop, :run, [{:pid, :c2}]},
        c2: {Fix.CowLoop, :suspend_and_resume, [{:pid, :c1}]}
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[ended, value]]
  end

  test "sys terminate", %{ebin: ebin} do
    {ended, value} = on_beam(:terminate)
    assert value == {:shutdown_now, 5}

    {r, results} =
      run("terminate", ebin,
        c1: {Fix.CowLoop, :run, [{:pid, :c2}]},
        c2: {Fix.CowLoop, :terminate, [{:pid, :c1}]}
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[ended, value]]
  end

  # After a hibernate nothing of the caller is left: the `after` of the try
  # the loop was started in never runs, and many rounds need no stack.
  test "proc_lib:hibernate/3 in a loop" do
    dir = Path.join(System.tmp_dir!(), "gla_lc_ebin")
    File.mkdir_p!(dir)

    {:ok, :gla_lc} =
      :compile.file(~c"test/fixtures/erl/gla_lc.erl", [:debug_info, {:outdir, to_charlist(dir)}])

    :code.add_patha(to_charlist(dir))
    :code.purge(:gla_lc)
    {:module, :gla_lc} = :code.load_file(:gla_lc)

    me = self()
    loop = spawn(fn -> :gla_lc.hib_start(me) end)
    assert :gla_lc.hib_client(loop) == {10, false}

    r =
      Check.run(%{
        name: "cowloop_hibernate",
        ebin: [dir],
        modules: [:gla_lc],
        clients: [
          c1: {:gla_lc, :hib_start, [{:pid, :c2}]},
          c2: {:gla_lc, :hib_client, [{:pid, :c1}]}
        ],
        # a stack of two frames would not hold four rounds
        bounds: %{max_mailbox: 6, min_int: 0, max_int: 50, max_timer_fires: 0, max_stack: 2},
        props: "scenarios/results_props.tla",
        observe: true
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)

    results =
      for obs <- r.terminals, uniq: true do
        for c <- [:c1, :c2],
            do: obs |> Value.get({:mv, "#{c}"}) |> List.last() |> Value.to_elixir()
      end

    assert results == [[{:stopped, 10}, {10, false}]]
  end
end
