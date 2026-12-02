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
  once (a second join of the same group stops the check). Not modelled:
  `monitor`, `monitor_scope`.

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
    Enum.each(pids, &local_pid/1)
    pids
  end

  defp local(pid) when is_pid(pid), do: local_pid(pid)
  defp local_pid(pid) when is_pid(pid) and node(pid) == node(), do: pid
  defp local_pid(other), do: :erlang.error({:nolocal, other})

  def get_members(group), do: K.pg_members(:pg, group)
  def get_members(scope, group), do: K.pg_members(scope, group)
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
