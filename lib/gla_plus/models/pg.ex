defmodule GlaPlus.Models.Pg do
  @moduledoc """
  `:pg` as the model has it (see `GlaPlus.Models.Registry` for how such a
  module is used). A scope is a process that does nothing, registered
  under the scope's name; the groups are kept by the kernel. A process
  that ends leaves its groups some time after it has ended, as on the
  BEAM, where the scope learns of the death by a monitor: until then it
  is still listed. On two nodes, each scope receives membership updates from its peer.

  Modelled: `start_link/0,1`, `join/2,3`, `leave/2,3`, `get_members/1,2`,
  `get_local_members/1,2`, `which_groups/0,1`. A process joins a group
  once (a second join of the same group stops the check).
  `monitor/1,2` and `monitor_scope/0,1` return a snapshot and then
  receive updates as the local scope applies them. `demonitor/1,2`
  flushes the corresponding notifications.
  Each subscriber can watch a group once and the
  scope once. Two scopes that meet can miss a join of each other's
  members, and up to OTP 28 a scope can end with `badkey` (docs/STEP41.md,
  step 220).

  The members that come from another node have the order of their joins
  on OTP 29. Up to OTP 28 a scope that is asked for all its members
  gives them in the order of their pids: every order is explored, from
  the moment the program can tell it (docs/STEP41.md, step 223).

  Not meant to be called on the BEAM.
  """
  alias GlaPlus.Prelude, as: K

  def start_link, do: start_link(:pg)

  def start_link(scope) do
    case Process.whereis(scope) do
      nil ->
        pid = spawn_link(fn -> K.idle() end)

        try do
          K.pg_new(scope, pid)
        rescue
          ArgumentError ->
            Process.unlink(pid)
            send(pid, :gla_idle_not_needed)
            {:error, {:already_started, Process.whereis(scope)}}
        else
          true ->
            {:ok, pid}
        end

      pid ->
        {:error, {:already_started, pid}}
    end
  end

  def join(group, pids), do: join(:pg, group, pids)
  def join(scope, group, pids), do: K.pg_join(scope, group, local(pids))
  # leave/3 of a scope that is not there: an exit with noproc on OTP 27
  # and 28 (a call to a server that is not there), badarg on OTP 29. As
  # the OTP this is compiled with has it.
  @absent (try do
             :pg.leave(:gla_plus_no_such_scope, :group, self())
           catch
             kind, _ -> kind
           end)

  def leave(group, pids), do: leave(:pg, group, pids)

  if @absent == :error do
    def leave(scope, group, pids), do: K.pg_leave_strict(scope, group, local(pids))
  else
    def leave(scope, group, pids), do: K.pg_leave(scope, group, local(pids))
  end

  defp local(pids) when is_list(pids) do
    local_pids(pids)
    pids
  end

  defp local(pid) when is_pid(pid), do: local_pid(pid)

  # Like pg:ensure_local/1, check each head before rejecting an improper
  # tail. Enum.each/2 would stop the translation on such a list.
  defp local_pids([]), do: :ok

  defp local_pids([pid | rest]) do
    local_pid(pid)
    local_pids(rest)
  end

  defp local_pid(pid) when is_pid(pid) and node(pid) == node(), do: pid
  defp local_pid(other), do: :erlang.error({:nolocal, other})

  # Since OTP 29 data_publisher acknowledges even an unknown reference.
  @publisher String.to_integer(System.otp_release()) >= 29
  def monitor_scope, do: monitor_scope(:pg)
  def monitor_scope(scope), do: watch(scope, :scope)
  def monitor(group), do: monitor(:pg, group)
  def monitor(scope, group), do: watch(scope, {:group, group})

  defp watch(scope, what) do
    case K.pg_watch(scope, what) do
      :noproc ->
        request = subscribe(what)
        exit({:noproc, {:gen_server, :call, [scope, request, :infinity]}})

      pair ->
        pair
    end
  end

  def demonitor(ref), do: demonitor(:pg, ref)

  def demonitor(scope, ref) do
    case K.pg_unwatch(scope, ref) do
      :noproc ->
        request = unsubscribe(ref)
        exit({:noproc, {:gen_server, :call, [scope, request, :infinity]}})

      true ->
        flush(ref)

      false ->
        unknown(ref)
    end
  end

  if @publisher do
    defp subscribe(what), do: {:subscribe, what}
    defp unsubscribe(ref), do: {:unsubscribe, ref}
    defp unknown(ref), do: flush(ref)
  else
    defp subscribe(:scope), do: :monitor
    defp subscribe({:group, group}), do: {:monitor, group}
    defp unsubscribe(ref), do: {:demonitor, ref}
    defp unknown(_ref), do: false
  end

  defp flush(ref) do
    receive do
      {^ref, action, _, _} when action in [:join, :leave] -> flush(ref)
    after
      0 -> :ok
    end
  end

  def get_members(group), do: K.pg_members(:pg, group)
  def get_members(scope, group), do: K.pg_members(scope, group)
  # (get_members/1,2 where the compiler sees that the order of the list makes
  # no difference: pg_readers/1)
  @doc false
  def get_members_any_order(scope, group), do: K.pg_members_any(scope, group)
  def get_local_members(group), do: K.pg_local(:pg, group)
  def get_local_members(scope, group), do: K.pg_local(scope, group)
  def which_groups, do: which_groups(:pg)
  def which_groups(scope), do: enumerate(K.pg_groups(scope))

  # The groups are the keys of an ETS table of type set: the order is not
  # specified (three groups 3, 2, 1 came back as [3, 2, 1] on OTP 28), so
  # every order is explored.
  defp enumerate([]), do: []
  defp enumerate([one]), do: [one]

  defp enumerate(groups) do
    first = GlaPlus.Model.choose(groups)
    [first | enumerate(List.delete(groups, first))]
  end
end
