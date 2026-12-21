defmodule GlaPlus.Upstream do
  @moduledoc """
  Pinned checkouts of open-source projects that tests run against,
  unmodified. Cloned and compiled on first use into `_gla/upstream`.
  """

  @pins %{
    # the revision the Phoenix.Tracker finding (T1) was reported against
    phoenix_pubsub: {"https://github.com/phoenixframework/phoenix_pubsub.git", "79d97f0"},
    # "Reject checkouts after deadline (#357)": has the fix for stale
    # ownership deadline timeouts (#355)
    db_connection: {"https://github.com/elixir-ecto/db_connection.git", "ee295a7"},
    # release 1.1.0
    nimble_pool: {"https://github.com/dashbitco/nimble_pool.git", "v1.1.0"},
    # an Erlang project: single files are compiled, see erl_ebin/2
    cowboy: {"https://github.com/ninenines/cowboy.git", "2.14.0"},
    # release 2.22.1 (2a94028). Oban does not compile without its
    # dependencies (Ecto): single files are compiled, see ex_ebin/2
    oban: {"https://github.com/oban-bg/oban.git", "v2.22.1"},
    # main of 2026-11-19 (054b6cc51e0d66daea0561fc7262c2e15f2ea4ba, after
    # 0.3.2): the replacement of Phoenix.Tracker, see
    # test/step90_group_test.exs
    group: {"https://github.com/phoenixframework/group.git", "054b6cc"},
    # release 0.10.0 (65e9f47), the node listener, membership API and registry
    horde: {"https://github.com/derekkraan/horde.git", "v0.10.0"},
    # main of 2025-10-22 (e35ad71fa729418622e179f84b1df77a116a6f33),
    # mix.exs says 0.2.1; one module, no dependencies at run time
    highlander: {"https://github.com/derekkraan/highlander.git", "e35ad71"}
  }

  @doc "The `ebin` directory of the project's compiled application."
  def ebin(project) do
    {url, rev} = Map.fetch!(@pins, project)
    dir = Path.join([GlaPlus.TLC.work_dir(), "upstream", "#{project}-#{rev}"])

    unless built(dir, project) do
      File.mkdir_p!(Path.dirname(dir))
      File.rm_rf!(dir)
      run!("git", ["clone", "-q", url, dir], File.cwd!())
      run!("git", ["checkout", "-q", rev], dir)
      # only the application itself: no deps are needed to compile it
      run!("mix", ["compile", "--no-deps-check"], dir, [{"MIX_ENV", "dev"}])
    end

    ebin = built(dir, project)
    Code.prepend_path(ebin)
    ebin
  end

  @doc """
  For an Erlang project: the named source files compiled with debug
  information into a directory of their own (no build tool, no
  dependencies). Returns that directory.
  """
  def erl_ebin(project, files) do
    {url, rev} = Map.fetch!(@pins, project)
    dir = Path.join([GlaPlus.TLC.work_dir(), "upstream", "#{project}-#{rev}"])
    out = source_ebin(dir)

    unless File.dir?(dir) do
      File.mkdir_p!(Path.dirname(dir))
      run!("git", ["clone", "-q", "--depth", "1", "--branch", rev, url, dir], File.cwd!())
    end

    File.mkdir_p!(out)

    for file <- files,
        not File.exists?(Path.join(out, Path.basename(file, ".erl") <> ".beam")) do
      {:ok, _} =
        :compile.file(
          to_charlist(Path.join(dir, file)),
          [:debug_info, {:outdir, to_charlist(out)}, {:i, to_charlist(Path.join(dir, "include"))}]
        )
    end

    Code.prepend_path(out)
    out
  end

  @doc """
  For an Elixir project that does not compile without its dependencies:
  the named source files compiled on their own, with debug information,
  into a directory of their own. What they refer to and is not among them
  (a behaviour, other modules of the project) is not there; a scenario
  stubs what it reaches. Returns that directory.
  """
  def ex_ebin(project, files) do
    {url, rev} = Map.fetch!(@pins, project)
    dir = Path.join([GlaPlus.TLC.work_dir(), "upstream", "#{project}-#{rev}"])
    out = source_ebin(dir)
    stamp = Path.join(out, "files-#{:erlang.phash2(files)}")

    unless File.dir?(dir) do
      File.mkdir_p!(Path.dirname(dir))
      run!("git", ["clone", "-q", "--depth", "1", "--branch", rev, url, dir], File.cwd!())
    end

    unless File.exists?(stamp) do
      File.mkdir_p!(out)
      run!("elixirc", ["--ignore-module-conflict", "-o", out | files], dir)
      File.write!(stamp, Enum.join(files, "\n"))
    end

    Code.prepend_path(out)
    out
  end

  # The checkout can be shared across version pairs. OTP 27 cannot
  # load the atom table written by a newer compiler.
  defp source_ebin(dir),
    do: Path.join(dir, "gla_ebin-#{System.version()}-otp-#{System.otp_release()}")

  # The build directory is _build/dev, or whatever the project configures
  # (db_connection builds into _build/shared).
  defp built(dir, project) do
    [dir, "_build", "*", "lib", to_string(project), "ebin"]
    |> Path.join()
    |> Path.wildcard()
    |> Enum.find(&(Path.wildcard(Path.join(&1, "*.beam")) != []))
  end

  def revision(project), do: @pins |> Map.fetch!(project) |> elem(1)

  @doc """
  The `ebin` of a patched copy of the project: `edit` receives the path of
  the copy and changes its sources. The copy is never put on the code path,
  so the original stays the version loaded in this VM.
  """
  def patched_ebin(project, name, edit) do
    {_url, rev} = Map.fetch!(@pins, project)
    _ = ebin(project)
    source = Path.join([GlaPlus.TLC.work_dir(), "upstream", "#{project}-#{rev}"])
    dir = source <> "-" <> name

    unless built(dir, project) do
      File.rm_rf!(dir)
      File.mkdir_p!(dir)

      # (a README too: some projects read it for their documentation)
      for entry <- ["lib", "mix.exs", "README.md"],
          File.exists?(Path.join(source, entry)),
          do: File.cp_r!(Path.join(source, entry), Path.join(dir, entry))

      edit.(dir)
      run!("mix", ["compile", "--no-deps-check"], dir, [{"MIX_ENV", "dev"}])
    end

    built(dir, project)
  end

  @doc """
  group with one piece of `lib/group/replica/data.ex` replaced: a mutant,
  to see that a property of test/step90_group_test.exs can fail. `from`
  has to occur exactly once.
  """
  def group_data_mutant_ebin(name, from, to) do
    patched_ebin(:group, name, fn dir ->
      path = Path.join(dir, "lib/group/replica/data.ex")
      source = File.read!(path)
      [_before, _after] = String.split(source, from)
      File.write!(path, String.replace(source, from, to))
    end)
  end

  @doc """
  db_connection as it was before "Ignore stale ownership deadline timeouts
  (#355)": the proxy has no clause for a deadline message that arrives
  after its holder was replaced or dropped.
  """
  def db_connection_before_355_ebin do
    patched_ebin(:db_connection, "pre355", fn dir ->
      path = Path.join(dir, "lib/db_connection/ownership/proxy.ex")
      source = File.read!(path)

      clause = """
        # Deadline timers are cancelled asynchronously, so their messages may arrive
        # after the holder has been transferred or replaced.
        def handle_info({:timeout, _deadline, {_ref, _holder, _pid, _len}}, state) do
          {:noreply, state}
        end

      """

      unless String.contains?(source, clause),
        do: raise("proxy.ex does not look as expected; the patch was written for ee295a7")

      File.write!(path, String.replace(source, clause, ""))
    end)
  end

  @doc """
  A mutant of NimblePool for the tests: the pool ignores the death of a
  client with a request in it, so a dead client's request stays queued
  and a worker handed to it never comes back.
  """
  def nimble_pool_ignores_down_ebin do
    patched_ebin(:nimble_pool, "ignores-down", fn dir ->
      path = Path.join(dir, "lib/nimble_pool.ex")
      source = File.read!(path)

      from = """
            %{^ref => request_ref} ->
              cancel_request_ref(request_ref, :DOWN, state)
      """

      to = """
            %{^ref => _request_ref} ->
              {:noreply, state}
      """

      unless String.contains?(source, from),
        do: raise("nimble_pool.ex does not look as expected; the patch was written for 1.1.0")

      File.write!(path, String.replace(source, from, to))
    end)
  end

  @doc """
  db_connection as it was before "Reject checkouts after deadline (#357)":
  `Holder.checkout_result` does not look at the deadline.
  """
  def db_connection_before_357_ebin do
    patched_ebin(:db_connection, "pre357", fn dir ->
      path = Path.join(dir, "lib/db_connection/holder.ex")
      source = File.read!(path)

      from = """
          if deadline_reached?(timeout) do
            err = checkout_deadline_error()
            disconnect(pool_ref, err)
            {:error, err}
          else
      """

      to = """
          if false and deadline_reached?(timeout) do
            err = checkout_deadline_error()
            disconnect(pool_ref, err)
            {:error, err}
          else
      """

      unless String.contains?(source, from),
        do: raise("holder.ex does not look as expected; the patch was written for ee295a7")

      File.write!(path, String.replace(source, from, to))
    end)
  end

  @doc """
  A candidate change for the `badarg` a client gets when the proxy deletes
  the holder between giving it away and the client's first use: the
  client's `:ets.update_element/3` in `Holder.checkout_call/5` gets the
  protection the lookup after it already has.
  """
  def db_connection_checkout_protected_ebin do
    patched_ebin(:db_connection, "checkout-protected-2", fn dir ->
      path = Path.join(dir, "lib/db_connection/holder.ex")
      source = File.read!(path)

      from = """
              :ets.update_element(holder, :conn, [{conn(:lock) + 1, lock} | ops])

              pool_ref =
                pool_ref(pool: pool, reference: ref, deadline: deadline, holder: holder, lock: lock)

              checkout_result(holder, pool_ref, checkin_time, timeout)
      """

      to = """
              try do
                :ets.update_element(holder, :conn, [{conn(:lock) + 1, lock} | ops])
              rescue
                ArgumentError ->
                  # The pool may have taken the holder back and deleted it already.
                  cancel_deadline(deadline)

                  {:error,
                   DBConnection.ConnectionError.exception(
                     "connection not available because the pool closed it during checkout"
                   )}
              else
                _ ->
                  pool_ref =
                    pool_ref(pool: pool, reference: ref, deadline: deadline, holder: holder, lock: lock)

                  checkout_result(holder, pool_ref, checkin_time, timeout)
              end
      """

      unless String.contains?(source, from),
        do: raise("holder.ex does not look as expected; the patch was written for ee295a7")

      File.write!(path, String.replace(source, from, to))
    end)
  end

  @doc """
  A candidate change for the queued checkout that is not served after a
  disconnect: when the proxy has given a broken connection back and stays
  alive, it forgets its client and serves the head of its queue the way it
  serves a first checkout (the body of the `%{holder: nil}` clause, moved
  into `pool_checkout/2`).
  """
  def db_connection_requeue_after_disconnect_ebin do
    patched_ebin(:db_connection, "serve-queue-after-disconnect", fn dir ->
      path = Path.join(dir, "lib/db_connection/ownership/proxy.ex")

      replacements = [
        {"""
                 %{holder: nil} = state
               ) do
             %{pool: pool, pool_opts: pool_opts, owner: {_, owner_ref}, post_checkout: post_checkout} =
         """,
         """
                 %{holder: nil} = state
               ) do
             pool_checkout(from, state)
           end

           defp pool_checkout(from, state) do
             %{pool: pool, pool_opts: pool_opts, owner: {_, owner_ref}, post_checkout: post_checkout} =
         """},
        {"""
                   if keep_alive? do
                     {:noreply, %{state | holder: nil}}
                   else
         """,
         """
                   if keep_alive? do
                     # The connection is gone and so is the client. A queued
                     # request gets a new connection.
                     state = %{state | holder: nil, client: nil}

                     case :queue.out(state.queue) do
                       {{:value, {_, from}}, queue} -> pool_checkout(from, %{state | queue: queue})
                       {:empty, _queue} -> {:noreply, state}
                     end
                   else
         """}
      ]

      patched =
        Enum.reduce(replacements, File.read!(path), fn {from, to}, source ->
          unless String.contains?(source, from),
            do: raise("proxy.ex does not look as expected; the patch was written for ee295a7")

          String.replace(source, from, to, global: false)
        end)

      File.write!(path, patched)
    end)
  end

  defp patch_state(name, replacements) do
    # the copy is rebuilt whenever the patch text changes
    version = replacements |> :erlang.phash2() |> Integer.to_string(36)

    patched_ebin(:phoenix_pubsub, name <> "-" <> version, fn dir ->
      path = Path.join(dir, "lib/phoenix/tracker/state.ex")

      patched =
        Enum.reduce(replacements, File.read!(path), fn {from, to}, source ->
          unless String.contains?(source, from),
            do: raise("state.ex does not look as expected; the patch was written for 79d97f0")

          String.replace(source, from, to, global: false)
        end)

      File.write!(path, patched)
    end)
  end

  @doc """
  First fix direction from the T1 issue draft: when a join would replace an
  entry with the same {topic, pid, key} from the same replica, keep the one
  with the higher clock. The stale join is dropped in `accumulate_joins/2`,
  so it reaches neither the tables nor the diff handed to the application.
  """
  def keep_higher_clock_ebin do
    patch_state("keep-higher-clock", [
      {"      if not match?(%{^replica => _}, context) or in?(context, clouds, tag) do\n        {pids, adds}",
       "      if not match?(%{^replica => _}, context) or in?(context, clouds, tag) or\n" <>
         "           superseded?(local, topic, pid, key, tag) do\n        {pids, adds}"},
      {"\n  @spec replica_users(t, name) :: [value]\n",
       """

         defp superseded?(%State{values: values}, topic, pid, key, {replica, clock}) do
           case :ets.lookup(values, {topic, pid, key}) do
             [{_key, _meta, {^replica, existing}}] -> existing > clock
             _other -> false
           end
         end

         @spec replica_users(t, name) :: [value]
       """}
    ])
  end

  @doc """
  An earlier, WRONG attempt at the same direction, kept to show that the
  properties catch it: it filters only what is written to the value table,
  so the stale join still goes to the application and into the pid index.
  """
  def filter_insert_only_ebin do
    patch_state("filter-insert-only", [
      {"    true = :ets.insert(local.values, joins)\n",
       "    true = :ets.insert(local.values, newer_only(local.values, joins))\n"},
      {"\n  @spec replica_users(t, name) :: [value]\n",
       """

         defp newer_only(values, joins) do
           Enum.reject(joins, fn {value_key, _meta, {replica, clock}} ->
             case :ets.lookup(values, value_key) do
               [{_key, _meta, {^replica, existing}}] -> existing > clock
               _other -> false
             end
           end)
         end

         @spec replica_users(t, name) :: [value]
       """}
    ])
  end

  @doc """
  Second direction from the draft: when a join overwrites an entry that has
  another tag, forget the overwritten tag (remove it from `clouds`) so it
  can be learned again.
  """
  def relearn_overwritten_ebin do
    patch_state("relearn-overwritten", [
      {"    {clouds, delta, leaves, removed_pids} = observe_removes(local, remote, remote_map)\n",
       """
           {clouds, delta, leaves, removed_pids} = observe_removes(local, remote, remote_map)

           clouds =
             Enum.reduce(joins, clouds, fn {value_key, _meta, tag}, acc ->
               case :ets.lookup(local.values, value_key) do
                 [{_key, _meta, old}] when old != tag -> delete_tag(acc, old)
                 _other -> acc
               end
             end)
       """}
    ])
  end

  @doc """
  The second direction carried through: an overwritten entry is treated as
  a leave of the old tag (reported, taken out of the pid index, forgotten
  in `clouds`) together with the join of the new one.
  """
  def replace_as_leave_ebin do
    patch_state("replace-as-leave", [
      {"    {clouds, delta, leaves, removed_pids} = observe_removes(local, remote, remote_map)\n",
       """
           {clouds, delta, leaves, removed_pids} = observe_removes(local, remote, remote_map)

           overwritten =
             Enum.reduce(joins, [], fn {value_key, _meta, tag}, acc ->
               case :ets.lookup(local.values, value_key) do
                 [{_key, _meta, old} = el] when old != tag ->
                   if Enum.member?(leaves, el), do: acc, else: [el | acc]

                 _other ->
                   acc
               end
             end)

           clouds = Enum.reduce(overwritten, clouds, fn {_, _, old}, acc -> delete_tag(acc, old) end)
           leaves = overwritten ++ leaves

           removed_pids =
             Enum.map(overwritten, fn {{topic, pid, key}, _, _} -> {pid, topic, key} end) ++
               removed_pids
       """}
    ])
  end

  @doc """
  Both together: a join older than what is held is dropped, and a join
  newer than what is held is reported as a leave of the old entry plus the
  join (the pid index then keeps one row).
  """
  def keep_higher_and_report_ebin do
    patch_state("keep-higher-and-report", [
      {"      if not match?(%{^replica => _}, context) or in?(context, clouds, tag) do\n        {pids, adds}",
       "      if not match?(%{^replica => _}, context) or in?(context, clouds, tag) or\n" <>
         "           superseded?(local, topic, pid, key, tag) do\n        {pids, adds}"},
      {"    {clouds, delta, leaves, removed_pids} = observe_removes(local, remote, remote_map)\n",
       """
           {clouds, delta, leaves, removed_pids} = observe_removes(local, remote, remote_map)

           overwritten =
             Enum.reduce(joins, [], fn {value_key, _meta, tag}, acc ->
               case :ets.lookup(local.values, value_key) do
                 [{_key, _meta, old} = el] when old != tag ->
                   if Enum.member?(leaves, el), do: acc, else: [el | acc]

                 _other ->
                   acc
               end
             end)

           leaves = overwritten ++ leaves

           removed_pids =
             Enum.map(overwritten, fn {{topic, pid, key}, _, _} -> {pid, topic, key} end) ++
               removed_pids
       """},
      {"\n  @spec replica_users(t, name) :: [value]\n",
       """

         defp superseded?(%State{values: values}, topic, pid, key, {replica, clock}) do
           case :ets.lookup(values, {topic, pid, key}) do
             [{_key, _meta, {^replica, existing}}] -> existing > clock
             _other -> false
           end
         end

         @spec replica_users(t, name) :: [value]
       """}
    ])
  end

  defp run!(cmd, args, dir, env \\ []) do
    # (the other project builds into its own directory, whatever this
    # one was told about its build)
    env = [{"MIX_BUILD_ROOT", nil}, {"MIX_BUILD_PATH", nil}, {"MIX_DEPS_PATH", nil} | env]
    {out, code} = System.cmd(cmd, args, cd: dir, stderr_to_stdout: true, env: env)
    if code != 0, do: raise("#{cmd} #{Enum.join(args, " ")} failed in #{dir}:\n#{out}")
  end
end
