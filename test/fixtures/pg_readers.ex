# What a program does with the members of a `:pg` group (step 223). A member
# is named by its place in the list that bob sends: 0 is the process that was
# started first, so it has the lowest pid. Two of bob's are in the group
# :red. On real nodes his scope is suspended until alice has read once.

# (a monitor that is made in another module than the one that reads)
defmodule Fix.PgReaders.Watch do
  def red, do: :pg.monitor(:team, :red)
end

defmodule Fix.PgReaders do
  defp model?, do: node() in [:left, :right]
  defp start, do: {:ok, _} = :pg.start_link(:team)
  defp idle, do: spawn(fn -> receive do: (:never -> :ok) end)

  # Until bob is in :here, where he comes after all others.
  defp here(bob) do
    if :pg.get_members(:team, :here) == [bob] do
      :ok
    else
      unless model?(), do: Process.sleep(1)
      here(bob)
    end
  end

  defp places(members, pids), do: Enum.map(members, &place(&1, pids, 0))
  defp place(pid, [pid | _], n), do: n
  defp place(pid, [_ | rest], n), do: place(pid, rest, n + 1)
  defp place(_, [], _), do: :other
  defp named([], _), do: :nobody
  defp named([pid | _], pids), do: place(pid, pids, 0)

  red = quote do: :pg.get_members(:team, :red)
  first = quote do: hd(var!(pids))
  size = quote do: length(var!(members))

  # {name, what it does, can it tell an order, is the order left open}
  @readers [
    number: {quote(do: length(unquote(red))), false, true},
    count: {quote(do: Enum.count(unquote(red))), false, true},
    empty: {quote(do: Enum.empty?(unquote(red))), false, true},
    is_nobody: {quote(do: unquote(red) == []), false, true},
    nobody_is: {quote(do: [] === unquote(red)), false, true},
    somebody: {quote(do: unquote(red) != []), false, true},
    only_one: {quote(do: unquote(red) == [unquote(first)]), false, true},
    asks: {quote(do: unquote(first) in unquote(red)), false, true},
    erl_member: {quote(do: :lists.member(unquote(first), unquote(red))), false, true},
    sort: {quote(do: places(Enum.sort(unquote(red)), var!(pids))), false, true},
    erl_sort: {quote(do: places(:lists.sort(unquote(red)), var!(pids))), false, true},
    usort: {quote(do: places(:lists.usort(unquote(red)), var!(pids))), false, true},
    set: {quote(do: MapSet.size(MapSet.new(unquote(red)))), false, true},
    clauses:
      {quote do
         case unquote(red) do
           [] -> :nobody
           _ -> :somebody
         end
       end, false, true},
    variable:
      {quote do
         var!(members) = unquote(red)
         var!(pid) = unquote(first)
         if var!(pid) in var!(members), do: :there, else: :not_there
       end, false, true},
    # nobody can tell the order, and it is not seen
    used_twice:
      {quote do
         var!(members) = unquote(red)
         {unquote(size), unquote(first) in var!(members)}
       end, false, false},
    in_a_function:
      {quote do
         var!(members) = unquote(red)
         Enum.map([1, 2], fn n -> n + unquote(size) end)
       end, false, false},
    reversed: {quote(do: length(Enum.reverse(unquote(red)))), false, false},
    # the order can be told
    first: {quote(do: named(unquote(red), var!(pids))), true, false},
    list_first: {quote(do: place(List.first(unquote(red)), var!(pids), 0)), true, false},
    at: {quote(do: place(Enum.at(unquote(red), 1), var!(pids), 0)), true, false},
    all: {quote(do: places(unquote(red), var!(pids))), true, false},
    same_as: {quote(do: unquote(red) == var!(pids)), true, false},
    matches:
      {quote do
         case unquote(red) do
           [] -> :nobody
           [var!(one) | _] -> place(var!(one), var!(pids), 0)
         end
       end, true, false},
    sent:
      {quote do
         send(self(), {:members, unquote(red)})
         receive do: ({:members, var!(got)} -> places(var!(got), var!(pids)))
       end, true, false},
    # (the last that is told is the first that hears)
    each:
      {quote do
         for var!(pid) <- unquote(red), do: send(self(), {:to, var!(pid)})

         receive do
           {:to, var!(one)} ->
             receive(do: ({:to, _} -> :ok), after: (0 -> :ok))
             place(var!(one), var!(pids), 0)
         after
           0 -> :nobody
         end
       end, true, false},
    wrong_first:
      {quote do
         named(GlaPlus.Prelude.pg_members_any(:team, :red), var!(pids))
       end, true, true}
  ]

  def readers(tells?, open?),
    do: for({name, {_, ^tells?, ^open?}} <- unquote(Macro.escape(@readers)), do: name)

  # Read twice: at once, and when all of bob's are there.
  for {name, {read, _, _}} <- @readers do
    def unquote(name)(bob) do
      var!(pids) = receive do: ({:joined, pids} -> pids)
      _ = var!(pids)
      start()
      before = unquote(read)
      send(bob, :go)
      here(bob)
      {before, unquote(read)}
    end
  end

  def bob(alice), do: joins(alice, [:one, :two])

  def joins(alice, names) do
    start()
    pids = for _ <- names, do: idle()
    :ok = :pg.join(:team, :red, pids)
    :ok = :pg.join(:team, :here, self())
    unless model?(), do: :ok = :sys.suspend(:team, :infinity)
    send(alice, {:joined, pids})
    receive do: (:go -> :ok)
    unless model?(), do: :ok = :sys.resume(:team, :infinity)
    :ok
  end

  # ---- for a replay, which holds the moment itself

  def sees(bob) do
    receive do: ({:joined, _} -> start())
    _ = bob
    length(:pg.get_members(:team, :red))
  end

  def joined(alice), do: two_groups(alice, [:red])
  def never_two(view), do: Map.get(view.result, :alice) != {:ok, 2}

  # ---- alice has a member of her own, and both scopes run from the start:
  # an answer that comes once more puts bob's in front of it (up to OTP 28)

  def mine_first(bob) do
    {pids, _} = mine(bob)
    places(:pg.get_members(:team, :red), pids)
  end

  def mine_length(bob) do
    {_, mine} = mine(bob)
    {length(:pg.get_members(:team, :red)), mine in :pg.get_members(:team, :red)}
  end

  # one reader that can tell the order of another group only
  def mine_mixed(bob) do
    {pids, _} = mine(bob)
    {length(:pg.get_members(:team, :red)), places(:pg.get_members(:team, :blue), pids)}
  end

  defp mine(bob) do
    start()
    pids = receive do: ({:joined, pids} -> pids)
    here(bob)
    mine = idle()
    :ok = :pg.join(:team, :red, mine)
    {pids, mine}
  end

  def both(alice), do: two_groups(alice, [:red])
  def both_groups(alice), do: two_groups(alice, [:red, :blue])

  defp two_groups(alice, groups) do
    start()
    pids = [idle(), idle()]
    for group <- groups, do: :ok = :pg.join(:team, group, pids)
    :ok = :pg.join(:team, :here, self())
    send(alice, {:joined, pids})
    :ok
  end

  # ---- bob's two are told one by one, and alice's own member (0) comes in
  # front of them: an answer that comes once more moves them before it only
  # if it has another order than the joins (PgUnsure of the kernel)

  def own_in_front(bob) do
    pids = receive do: ({:joined, pids} -> pids)
    start()
    here(bob)
    send(bob, :more)
    until_there(List.last(pids))
    mine = idle()
    :ok = :pg.join(:team, :red, mine)
    before = places(:pg.get_members(:team, :red), [mine | pids])
    {before, places(:pg.get_members(:team, :red), [mine | pids])}
  end

  defp until_there(pid),
    do: if(pid in :pg.get_members(:team, :red), do: :ok, else: until_there(pid))

  def one_by_one(alice) do
    start()
    [first | _] = pids = [idle(), idle()]
    :ok = :pg.join(:team, :blue, [first])
    :ok = :pg.join(:team, :here, self())
    send(alice, {:joined, pids})
    receive do: (:more -> :ok)
    for pid <- pids, do: :ok = :pg.join(:team, :red, pid)
    :ok
  end

  # ---- alice watches :red and reads the length of :blue only. {was she told
  # of the members (or were they in the snapshot), in which order, how many
  # are in :blue, the order in which they leave when the link is cut}

  def watches(bob) do
    pids = receive do: ({:joined, pids} -> pids)
    start()
    {ref, snapshot} = Fix.PgReaders.Watch.red()
    told? = snapshot == []
    got = if told?, do: receive(do: ({^ref, :join, :red, new} -> new)), else: snapshot
    here(bob)
    blue = length(:pg.get_members(:team, :blue))
    true = Node.disconnect(node(bob))
    left = receive do: ({^ref, :leave, :red, gone} -> gone)
    {told?, places(got, pids), blue, places(left, pids)}
  end
end

defmodule Fix.PgReaderStub do
  @compile {:no_warn_undefined, {:pg, :get_members_any_order, 2}}
  def unavailable, do: :pg.get_members_any_order(:team, :red)
  def result(view), do: view.result.alice

  # The first member is the younger process. A replacement for Enum.to_list/1
  # inside MapSet.new/1 or :lists.member/2 inside Enum.__in__/2 can tell.
  def first([p | _]), do: [p]
  def is_first(p, [q | _]), do: p == q

  def read(how) do
    {:ok, scope} = :pg.start_link(:gla_pg_reader)
    other = spawn(fn -> receive do: (:done -> :ok) end)
    :ok = :pg.join(:gla_pg_reader, :red, [other, self()])

    result =
      case how do
        :set ->
          MapSet.member?(MapSet.new(:pg.get_members(:gla_pg_reader, :red)), self())

        :in ->
          self() in :pg.get_members(:gla_pg_reader, :red)

        :beam ->
          members = :pg.get_members(:gla_pg_reader, :red)
          {MapSet.member?(MapSet.new(first(members)), self()), is_first(self(), members)}
      end

    send(other, :done)

    if how == :beam do
      Process.unlink(scope)
      Process.exit(scope, :kill)
    end

    result
  end
end
