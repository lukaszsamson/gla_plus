defmodule GlaPlus.Step66RequestsTest do
  @moduledoc """
  What the census still listed after step 37 and could be written:
  `gen_server:send_request/2` with `wait_response/2`,
  `receive_response/2` and `check_response/2` (a call in two halves),
  `URI.new/1` (OTP's `uri_string`, from its source) and
  `erlang:iolist_to_iovec/1`. Each case is compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  @tag :full
  test "send_request and the three ways to take the reply: the BEAM's outcome and no other" do
    stmts = [
      # the reply
      """
      isolated(fn ->
        {:ok, s} = GenServer.start_link(Srv, 1)
        r = :gen_server.send_request(s, :get)
        a = :gen_server.wait_response(r, :infinity)
        r2 = :gen_server.send_request(s, {:add, 4})
        b = :gen_server.receive_response(r2, 5000)
        {a, b, GenServer.call(s, :get), is_reference(r)}
      end)
      """,
      # two requests open at once, answered in the other order
      """
      isolated(fn ->
        {:ok, s} = GenServer.start_link(Srv, 1)
        r1 = :gen_server.send_request(s, {:add, 2})
        r2 = :gen_server.send_request(s, :get)
        b = :gen_server.wait_response(r2, :infinity)
        a = :gen_server.wait_response(r1, :infinity)
        {a, b}
      end)
      """,
      # the server stops while the request is open; a name nobody has
      """
      isolated(fn ->
        Process.flag(:trap_exit, true)
        {:ok, s} = GenServer.start_link(Srv, 1)
        r = :gen_server.send_request(s, {:stop, :shutdown})
        a = :gen_server.wait_response(r, :infinity)
        r2 = :gen_server.send_request(s, :get)
        b = :gen_server.wait_response(r2, :infinity)
        r3 = :gen_server.send_request(:fz_nobody, :get)
        c = :gen_server.receive_response(r3, :infinity)
        {a, b == {:error, {:noproc, s}}, c}
      end)
      """,
      # check_response on messages taken by hand; a reply by hand; no reply yet
      """
      isolated(fn ->
        {:ok, s} = GenServer.start_link(Srv, 7)
        r = :gen_server.send_request(s, :noreply)
        a = :gen_server.check_response({:other, 1}, r)
        b = receive do m -> :gen_server.check_response(m, r) end
        c = :gen_server.wait_response(r, 0)
        {a, b, c}
      end)
      """
    ]

    results = Fuzz.Proc.compare(stmts)
    bad = for {s, r} <- Enum.zip(stmts, results), r != :same, do: {s, r}
    assert bad == []
  end

  # Review round 10 (GPT): the reply was {Ref, Reply} in the model, so a
  # message of the program's own with that shape was taken for it. It is
  # {[alias | Ref], Reply}, as gen.erl has it.
  @tag :full
  test "a message that only looks like a reply is not one" do
    source = """
    isolated(fn ->
      {:ok, s} = GenServer.start_link(Srv, 7)
      r = :gen_server.send_request(s, :get)
      a = :gen_server.check_response({r, :unrelated}, r)
      send(self(), {r, :mine})
      b = :gen_server.wait_response(r, :infinity)
      c = receive do m -> m == {r, :mine} end
      r2 = :gen_server.send_request(s, :noreply)
      d = receive do {[:alias | ^r2], v} = m -> {v, :gen_server.check_response(m, r2)} end
      {a, b, c, d}
    end)
    """

    assert Fuzz.Proc.compare([source]) == [:same]
  end

  # After its timeout receive_response/2 gives the request up: a reply
  # that is sent later is dropped (the alias has ended). wait_response/2
  # keeps it open, and the late reply is taken by the next call.
  @late """
  isolated(fn ->
    me = self()
    s = spawn(fn ->
      receive do
        {:"$gen_call", from, :q} ->
          send(me, :got)
          receive do :go -> GenServer.reply(from, :late) end
          send(me, :replied)
      end
    end)
    r = :gen_server.send_request(s, :q)
    receive do :got -> :ok end
    a = :gen_server.WAIT(r, 10)
    send(s, :go)
    receive do :replied -> :ok end
    b = :gen_server.wait_response(r, 0)
    c = receive do m -> m after 0 -> :nothing end
    {a, b, c}
  end)
  """

  @tag :full
  test "a reply after the timeout: dropped after receive_response/2, taken after wait_response/2" do
    given_up = String.replace(@late, "WAIT", "receive_response")
    kept = String.replace(@late, "WAIT", "wait_response")
    assert Fuzz.Proc.compare([given_up, kept]) == [:same, :same]
  end

  test "receive_response/2 of a request nobody answers is :timeout" do
    source = """
    isolated(fn ->
      s = spawn(fn -> receive do :stop -> :ok end end)
      r = :gen_server.send_request(s, :never)
      :gen_server.receive_response(r, 10)
    end)
    """

    assert Fuzz.Proc.compare([source]) == [:same]
  end

  test "URI.new/1, URI.new!/1 and iolist_to_iovec/1: the BEAM's results" do
    statements = [
      ~S|URI.new("https://elixir-lang.org/a?b=1#c")|,
      ~S|URI.new("http://u:p@host:8080/x")|,
      ~S|URI.new("/just/a/path")|,
      ~S|URI.new("")|,
      ~S|URI.new("foo")|,
      ~S|URI.new("http://a/%zz")|,
      ~S|URI.new!("mailto:a@b.c")|,
      ~S|URI.new!("http://a/%zz")|,
      ~S|URI.new!("//host/p")|,
      ~S|:erlang.iolist_to_iovec(["ab", [?c, "d"]])|,
      ~S|:erlang.iolist_to_iovec("")|,
      ~S|:erlang.iolist_to_iovec([[], ""])|,
      ~S{:erlang.iolist_to_iovec(["a" | "b"])},
      ~S|:erlang.iolist_to_iovec(:a)|,
      ~S|:erlang.iolist_to_iovec([300])|,
      # (a comprehension into a binary: the primop bs_init_writable,
      # which Elixir 1.19's URI.encode/2 needs)
      ~S|for <<c <- "abc">>, into: "", do: <<c + 1>>|,
      ~S|URI.encode("a b&c/d?é")|
    ]

    results = Fuzz.compare(statements, bounds: %{max_int: 100_000})
    bad = for {s, r} <- Enum.zip(statements, results), r != :same, do: {s, r}
    assert bad == []
  end
end
