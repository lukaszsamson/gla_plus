# Group leaders and URI.
defmodule Fix.Batch61 do
  # a process started during the run has its parent's group leader
  def leader_inherited do
    gl = Process.group_leader()
    parent = self()
    pid = spawn(fn -> send(parent, {:gl, Process.group_leader()}) end)

    receive do
      {:gl, g} -> {is_pid(gl), g == gl, pid != gl, :erlang.group_leader() == gl}
    end
  end

  # as Phoenix.CodeReloader and ExUnit's capture do: another leader while
  # something runs, then the old one again
  def leader_swapped do
    parent = self()
    proxy = spawn(fn -> receive(do: (:stop -> :ok)) end)
    old = Process.group_leader()
    true = Process.group_leader(self(), proxy)
    spawn(fn -> send(parent, {:child, Process.group_leader()}) end)
    mine = Process.group_leader()
    true = Process.group_leader(self(), old)

    receive do
      {:child, g} -> {mine == proxy, g == proxy, Process.group_leader() == old}
    end
  end

  def leader_of_another do
    parent = self()

    pid =
      spawn(fn ->
        receive do
          :go -> send(parent, {:gl, Process.group_leader()})
        end
      end)

    true = :erlang.group_leader(self(), pid)
    send(pid, :go)

    receive do
      {:gl, g} -> {g == self(), Process.group_leader() == self()}
    end
  end

  def leader_of_the_dead do
    {pid, ref} = spawn_monitor(fn -> :ok end)

    receive do
      {:DOWN, ^ref, _, _, _} ->
        try do
          Process.group_leader(pid, self())
        catch
          :error, reason -> {:error, reason}
        end
    end
  end

  def leader_not_a_pid do
    try do
      Process.group_leader(self(), :nobody)
    catch
      :error, reason -> {:error, reason}
    end
  end

  # an I/O request: not in the model
  def leader_asked do
    send(Process.group_leader(), {:io_request, self(), make_ref(), {:put_chars, :unicode, "x"}})
    :sent
  end

  def uri(string) do
    u = URI.parse(string)
    {u.scheme, u.userinfo, u.host, u.port, u.path, u.query, u.fragment, u.authority}
  end

  def uri_round(string), do: string |> URI.parse() |> URI.to_string()
  def uri_struct(string), do: URI.parse(string)
  def uri_encode(string), do: {URI.encode(string), URI.encode_www_form(string)}
  def uri_decode(string), do: {URI.decode(string), URI.decode_www_form(string)}
  def uri_query(map), do: URI.encode_query(map)
  def uri_decode_query(string), do: URI.decode_query(string)
  def uri_port(scheme), do: URI.default_port(scheme)

  def uri_append(string, path),
    do: string |> URI.parse() |> URI.append_path(path) |> URI.to_string()

  def uri_merge(a, b), do: a |> URI.merge(b) |> URI.to_string()
end
