defmodule GlaPlus.Step113HarnessTest do
  @moduledoc """
  Step 113, the parts of the review that are not about laws:

    * `GlaPlus.TwoNodes.norm/2` goes through maps (keys and values) and
      structs as through tuples and lists;
    * the real-node harness starts its nodes inside its cleanup
      (`GlaPlus.NodeRestarts.with_nodes/3`): a node that does not start
      does not leave the ones before it running;
    * every run has a directory of its own (`GlaPlus.RunDir.prepare/3`):
      two checks with one name at once do not write into or delete each
      other's, and `_gla/runs/NAME` is a link to the latest.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, NodeRestarts, RunDir, Scenario, TwoNodes}

  @moduletag :capture_log
  @moduletag timeout: 300_000

  defmodule Box do
    @moduledoc false
    defstruct [:owner, :others]
  end

  describe "norm/2" do
    test "pids in maps, keys and values, and in structs, numbered as in tuples" do
      a = spawn(fn -> :ok end)
      b = spawn(fn -> :ok end)
      names = %{:real@host => :left}

      # (one key: the map's order is the order of the numbers)
      assert TwoNodes.norm({a, %{a => b}}, names) == {{:pid, 1}, %{{:pid, 1} => {:pid, 2}}}

      assert TwoNodes.norm(%{owner: a, node: :real@host}, names) == %{
               owner: {:pid, 1},
               node: :left
             }

      assert TwoNodes.norm(%{:real@host => [a]}, names) == %{left: [{:pid, 1}]}

      assert TwoNodes.norm(%Box{owner: a, others: [b, a]}, names) ==
               %Box{owner: {:pid, 1}, others: [{:pid, 2}, {:pid, 1}]}

      # keyword lists and improper lists
      assert TwoNodes.norm([holder: a, node: :real@host], names) ==
               [holder: {:pid, 1}, node: :left]

      assert TwoNodes.norm([a | b], names) == [{:pid, 1} | {:pid, 2}]
      assert TwoNodes.norm({:ok, [%{key: {a, [b]}}]}) == {:ok, [%{key: {{:pid, 1}, [{:pid, 2}]}}]}
    end

    test "which pids are the same one is kept, not who they are" do
      a = spawn(fn -> :ok end)
      b = spawn(fn -> :ok end)
      assert TwoNodes.norm(%{x: a, y: a}) == TwoNodes.norm(%{x: b, y: b})
      refute TwoNodes.norm(%{x: a, y: b}) == TwoNodes.norm(%{x: a, y: a})
    end
  end

  describe "who can connect to a node of a test run" do
    defp node_of_run(name) do
      {:ok, peer, node} =
        NodeRestarts.start_peer(%{name: name, host: ~c"127.0.0.1", longnames: true})

      on_exit(fn ->
        try do
          :peer.stop(peer)
        catch
          _, _ -> :ok
        end
      end)

      {peer, node}
    end

    # the addresses of the sockets of a node that listen
    defp listens(peer) do
      for port <- :peer.call(peer, :erlang, :ports, []),
          {:ok, {ip, _}} <- [:peer.call(peer, :inet, :sockname, [port])],
          {:error, :enotconn} <- [:peer.call(peer, :inet, :peername, [port])],
          do: ip
    end

    # what the node was started with: as the node has it, and as the
    # other users of the machine see it (ps)
    defp command_line(peer) do
      os_pid = :peer.call(peer, :os, :getpid, [])
      {ps, 0} = System.cmd("ps", ["-ww", "-o", "args=", "-p", to_string(os_pid)])
      assert ps =~ "inet_dist_use_interface"

      ps <>
        inspect(
          {:peer.call(peer, :init, :get_arguments, []),
           :peer.call(peer, :init, :get_plain_arguments, [])},
          limit: :infinity,
          printable_limit: :infinity
        )
    end

    test "it listens on this machine only; its cookie is drawn and in no command line" do
      id = System.unique_integer([:positive])
      {pa, _na} = node_of_run(:"gla_listen_a#{id}")
      {pb, nb} = node_of_run(:"gla_listen_b#{id}")

      cookie = NodeRestarts.cookie()
      assert "gla" <> drawn = Atom.to_string(cookie)
      assert byte_size(drawn) == 32
      # one cookie for the VM, whoever asks first
      assert Enum.uniq(Task.await_many(for _ <- 1..8, do: Task.async(&NodeRestarts.cookie/0))) ==
               [cookie]

      for peer <- [pa, pb] do
        assert listens(peer) == [{127, 0, 0, 1}]
        assert :peer.call(peer, :erlang, :get_cookie, []) == cookie
        line = command_line(peer)
        refute line =~ drawn
        refute line =~ "cookie"
      end

      assert :peer.call(pa, :net_kernel, :connect_node, [nb]) == true

      # a node that is started again under the name of one that was
      # stopped has the cookie too, and can be connected to
      :ok = :peer.stop(pb)
      {pb2, ^nb} = node_of_run(:"gla_listen_b#{id}")
      assert listens(pb2) == [{127, 0, 0, 1}]
      line = command_line(pb2)
      refute line =~ drawn
      refute line =~ "cookie"
      assert :peer.call(pa, :net_kernel, :connect_node, [nb]) == true
      assert :peer.call(pb2, :erlang, :nodes, []) == [:peer.call(pa, :erlang, :node, [])]

      # (the control: with another cookie it cannot)
      true = :peer.call(pb2, :erlang, :disconnect_node, [:peer.call(pa, :erlang, :node, [])])
      true = :peer.call(pb2, :erlang, :set_cookie, [:"another#{id}"])
      assert :peer.call(pa, :net_kernel, :connect_node, [nb]) == false
    end

    test "a cookie among the arguments is refused" do
      assert_raise ArgumentError, ~r/can be read by other users/, fn ->
        NodeRestarts.start_peer(%{args: [~c"-setcookie", ~c"known"]})
      end
    end
  end

  describe "the nodes are started inside the cleanup" do
    # (the seam: with_nodes/3 is what TwoNodes.run/5 and ThreeNodes.run/3
    # start their nodes with; here the second start fails)
    test "a node that does not start: the one before it is stopped" do
      parent = self()

      start = fn
        :one ->
          {:ok, peer, node} = :peer.start(%{connection: :standard_io})
          NodeRestarts.track(peer)
          send(parent, {:started, peer})
          {peer, node}

        :two ->
          raise "the second node does not start"
      end

      assert_raise RuntimeError, ~r/second node/, fn ->
        NodeRestarts.with_nodes([:one, :two], start, fn _ -> flunk("not reached") end)
      end

      assert_received {:started, peer}
      refute Process.alive?(peer)
      assert Process.get(:gla_node_restarts) == nil
    end

    test "a caller trapping exits receives no EXIT from the starters" do
      Process.flag(:trap_exit, true)
      start = fn side -> {self(), side} end

      assert [{_, :left}, {_, :right}] = NodeRestarts.with_nodes([:left, :right], start, & &1)
      refute_received {:EXIT, _, _}
    end

    test "a failed start and a sibling still booting both get cleaned up" do
      parent = self()

      start = fn side ->
        # A controller, like :peer.start/1, is an unlinked GenServer.
        {:ok, peer} = Agent.start(fn -> side end)
        NodeRestarts.track(peer)
        send(parent, {side, self(), peer})
        receive do: (:proceed -> :ok)
        if side == :one, do: throw(:boot_failed)
        {peer, side}
      end

      run =
        Task.async(fn ->
          catch_throw(
            NodeRestarts.with_nodes([:one, :two], start, fn _ -> flunk("not reached") end)
          )
        end)

      assert_receive {:one, first, a}, 5000
      assert_receive {:two, second, b}, 5000
      mon = Process.monitor(first)
      send(first, :proceed)
      assert_receive {:DOWN, ^mon, :process, ^first, :normal}, 5000
      send(second, :proceed)
      assert Task.await(run) == :boot_failed
      refute Process.alive?(a)
      refute Process.alive?(b)
    end

    test "every node is stopped when the function returns" do
      start = fn _side ->
        {:ok, peer, node} = :peer.start(%{connection: :standard_io})
        NodeRestarts.track(peer)
        {peer, node}
      end

      started = NodeRestarts.with_nodes([:one, :two], start, & &1)
      assert length(started) == 2
      for {peer, _node} <- started, do: refute(Process.alive?(peer))
    end
  end

  describe "a directory for each run" do
    defp runs, do: Path.join(GlaPlus.TLC.work_dir(), "runs")

    test "two runs of one name at once: each keeps its own files" do
      name = "step113_same_name"
      parent = self()

      run = fn text, wait_for ->
        dir = RunDir.prepare(name, [], %{"MC.cfg" => text})
        send(parent, {:prepared, text})
        if wait_for, do: receive(do: (^wait_for -> :ok))
        {dir, File.read!(Path.join(dir, "MC.cfg"))}
      end

      first = Task.async(fn -> run.("first", :go) end)
      assert_receive {:prepared, "first"}, 5_000
      # (the second prepares while the first still uses its directory)
      second = Task.async(fn -> run.("second", nil) end)
      assert_receive {:prepared, "second"}, 5_000
      send(first.pid, :go)

      {dir1, text1} = Task.await(first)
      {dir2, text2} = Task.await(second)
      assert {text1, text2} == {"first", "second"}
      assert dir1 != dir2

      # _gla/runs/NAME is the latest
      link = Path.join(runs(), name)
      assert File.read_link(link) == {:ok, Path.basename(dir2)}
      assert RunDir.latest(dir2) == link
      assert RunDir.latest(dir1) == dir1
      assert File.read!(Path.join(link, "MC.cfg")) == "second"
    end

    test "a process that runs one name again keeps one directory; another's alive is kept" do
      name = "step113_again"
      d1 = RunDir.prepare(name, [], %{})
      d2 = RunDir.prepare(name, [], %{})
      refute File.exists?(d1)
      assert File.dir?(d2)

      # a run of a process that is still alive is not deleted ...
      parent = self()

      holder =
        spawn(fn ->
          send(parent, {:dir, RunDir.prepare(name, [], %{})})
          receive do: (:stop -> :ok)
        end)

      assert_receive {:dir, d3}, 5_000
      d4 = RunDir.prepare(name, [], %{})
      assert File.dir?(d3)

      # ... until it has ended
      ref = Process.monitor(holder)
      send(holder, :stop)
      assert_receive {:DOWN, ^ref, :process, _, _}, 5_000
      _d5 = RunDir.prepare(name, [], %{})
      refute File.exists?(d3) or File.exists?(d4)
    end

    test "a directory of another OS process: kept while it runs, deleted when it has ended" do
      name = "step113_os"
      File.mkdir_p!(runs())
      # (pid 1 runs; a shell that has said its pid has ended)
      {ended, 0} = System.cmd("sh", ["-c", "echo $$"])
      alive = Path.join(runs(), "#{name}.1-1")
      dead = Path.join(runs(), "#{name}.#{String.trim(ended)}-1")
      for d <- [alive, dead], do: File.mkdir_p!(d)
      dir = RunDir.prepare(name, [], %{})
      assert File.dir?(alive) and File.dir?(dir)
      refute File.exists?(dead)
      File.rm_rf!(alive)
    end

    test "_gla/runs/NAME of a version before the links, a directory, is replaced" do
      name = "step113_legacy"
      legacy = Path.join(runs(), name)
      File.rm_rf!(legacy)
      File.mkdir_p!(legacy)
      File.write!(Path.join(legacy, "MC.out"), "old")
      dir = RunDir.prepare(name, [], %{})
      assert File.read_link(legacy) == {:ok, Path.basename(dir)}
    end

    @tag :tlc
    test "two checks of one name at once each have their own result" do
      load = fn file -> Map.put(Scenario.load(file), :name, "step113_counter") end
      lost = load.("examples/counter/lost_update.exs")
      repaired = load.("examples/counter/repaired.exs")

      [r1, r2] =
        [lost, repaired]
        |> Enum.map(fn s -> Task.async(fn -> Check.run(s) end) end)
        |> Enum.map(&Task.await(&1, 120_000))

      assert {r1.kind, r1.property} == {:counterexample, "NoLostIncrement"}, Check.format(r1)
      assert r2.kind == :pass, Check.format(r2)
      assert r1.dir != r2.dir
    end
  end
end
