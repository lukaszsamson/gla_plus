# The scenarios of test/step98_group_three_nodes_test.exs as data: what
# the client of each node does, for the model (Fix.GroupThree.client/2)
# and for three real nodes (Fix.GroupThreePeer). No code of a model.
defmodule Fix.GroupThreeSteps do
  @line [{:a, :b}, {:b, :c}]

  # How the three shards come to know each other, before the clients'
  # own steps. Three shards that start at the same moment, or find each
  # other at the same moment, are a product of what each does, so they
  # are started and linked one after the other:
  #
  #   :all    a - b and b - c are there at the start. a's shard starts at
  #           0, b's at 100 and c's at 1100: each asks the shards of the
  #           nodes its node has a link to (replica.ex:451), which is
  #           one shard that is running. a - c is made at 2000
  #           (`Node.connect/1`): both shards hear `nodeup` and ask.
  #   :line   the same without a - c.
  #   :apart  no link; the shards start at 0, 100 and 200.
  #
  # The clients' steps begin at 3000 (`:apart`: at 1000). `times` is
  # what `System.system_time/0` is in the shards of a, b and c.
  def formed(shape, [a, b, c], {ta, tb, tc} \\ {1, 2, 3}) do
    case shape do
      :apart ->
        [
          [{:start, ta}, {:sleep, 1000}] ++ a,
          [{:sleep, 100}, {:start, tb}, {:sleep, 900}] ++ b,
          [{:sleep, 200}, {:start, tc}, {:sleep, 800}] ++ c
        ]

      _ ->
        last = if shape == :all, do: [{:heal, :c}, :quiet], else: [:quiet]

        [
          [{:start, ta}, {:sleep, 2000}] ++ last ++ a,
          [{:sleep, 100}, {:start, tb}, {:sleep, 2900}] ++ b,
          [{:sleep, 1100}, {:start, tc}, {:sleep, 1900}] ++ c
        ]
    end
  end

  # the links at the start
  def links(:apart), do: []
  def links(_shape), do: @line

  def names do
    [:found, :join, :leave, :link_goes, :cut, :line_join, :line_link_goes, :line_conflict] ++
      [:apart_conflict, :withdrawn]
  end

  # No links. a registers "k" at 0; b registers it at 100 (the later
  # time) and unregisters it at 200. a - b is made at 1000; a and b are
  # read at 2000 and 2100. c has no part.
  def scenario(:withdrawn) do
    {:apart, false,
     [
       [:trap, {:register, "k"}, :quiet, {:heal, :b}, :quiet] ++ told(),
       [:trap, {:sleep, 100}, {:register, "k"}, {:sleep, 100}, {:unregister, "k"}] ++
         [{:sleep, 1900}] ++ told(),
       [{:sleep, 2500}, :read]
     ]}
  end

  # {shape, auto_connect, the steps of a, b and c after the formation}
  # (times in the comments: from the moment the formation is done)
  def scenario(:found) do
    {:all, true,
     [[:peers, :read], [{:sleep, 250}, :peers, :read], [{:sleep, 500}, :peers, :read]]}
  end

  def scenario(:join) do
    {:all, true,
     [[{:join, "room"}, :quiet, :read], [{:sleep, 1250}, :read], [{:sleep, 1500}, :read]]}
  end

  def scenario(:leave) do
    {:all, true,
     [
       [{:join, "room"}, :quiet, :read, :quiet, {:leave, "room"}, :quiet, :read],
       [{:sleep, 1250}, :read, {:sleep, 2000}, :read],
       [{:sleep, 1500}, :read, {:sleep, 2000}, :read]
     ]}
  end

  # b and c are members; a - c goes at 1000 and is made again at 3000;
  # read at 2000 and at 4000
  def scenario(:link_goes) do
    {:all, true,
     [
       [:quiet, {:part, :c}, :quiet, :read, :quiet, {:heal, :c}, :quiet, :read],
       [{:join, "room"}, {:sleep, 2250}, :read, {:sleep, 2000}, :read],
       [{:sleep, 100}, {:join, "room"}, {:sleep, 2400}, :read, {:sleep, 2000}, :read]
     ]}
  end

  # a is a member. b leaves a at 1000 and c at 2000; b and c join at
  # 3000 and 3100; b comes back to a at 4000 and to c at 5000; read at
  # 3500, 4500 and 5500
  def scenario(:cut) do
    {:all, true,
     [
       [{:join, "room"}, {:sleep, 3500}, :read, :quiet, :read, :quiet, :read],
       [:quiet, {:part, :a}, :quiet, {:part, :c}, :quiet, {:join, "room"}, {:sleep, 600}, :read] ++
         [{:sleep, 400}, {:heal, :a}, {:sleep, 600}, :read] ++
         [{:sleep, 400}, {:heal, :c}, {:sleep, 600}, :read],
       [{:sleep, 3100}, {:join, "room"}, {:sleep, 600}, :read, :quiet, :read, :quiet, :read]
     ]}
  end

  # no a - c link, and none is made by itself. a joins at 0 and c at
  # 100; read at 1000; a - c is made at 2000; read at 3000
  def scenario(:line_join) do
    {:line, false,
     [
       [{:join, "room"}, :quiet, :read, :quiet, {:heal, :c}, :quiet, :read],
       [{:sleep, 1250}, :read, {:sleep, 2000}, :read],
       [{:sleep, 100}, {:join, "room"}, {:sleep, 1400}, :read, {:sleep, 2000}, :read]
     ]}
  end

  # no a - c link. a joins at 0 and c at 100; b - c goes at 1000 and is
  # made again at 3000; read at 2000 and at 4000
  def scenario(:line_link_goes) do
    {:line, false,
     [
       [{:join, "room"}, {:sleep, 2250}, :read, {:sleep, 2000}, :read],
       [:quiet, {:part, :c}, :quiet, :read, :quiet, {:heal, :c}, :quiet, :read],
       [{:sleep, 100}, {:join, "room"}, {:sleep, 2400}, :read, {:sleep, 2000}, :read]
     ]}
  end

  # the same with a registration of "k" by a and by c
  def scenario(:line_conflict) do
    {:line, false,
     [
       [:trap, {:register, "k"}, :quiet] ++
         told() ++ [:quiet, {:heal, :c}, :quiet] ++ told(),
       [{:sleep, 1250}, :claims, :read, {:sleep, 2000}, :claims, :read],
       [:trap, {:sleep, 100}, {:register, "k"}, {:sleep, 1400}] ++
         told() ++ [{:sleep, 2000}] ++ told()
     ]}
  end

  # No links. a, b and c register "k" at 0, 100 and 200. a - b is made
  # at 1000 and b - c at 2000: a is read at 1500 and at 2500, b at 2600.
  # a - c is made at 3000; all are read from 4000 on.
  def scenario(:apart_conflict) do
    {:apart, false,
     [
       [:trap, {:register, "k"}, :quiet, {:heal, :b}, {:sleep, 500}] ++
         told() ++ [:quiet] ++ told() ++ [{:sleep, 500}, {:heal, :c}, :quiet] ++ told(),
       [:trap, {:sleep, 100}, {:register, "k"}, {:sleep, 1900}, {:heal, :c}, {:sleep, 600}] ++
         told() ++ [{:sleep, 1650}] ++ told(),
       [:trap, {:sleep, 200}, {:register, "k"}, {:sleep, 4300}] ++ told()
     ]}
  end

  # every client registers "k" at the same moment, all linked (no test:
  # the search did not end in 23 minutes)
  def scenario(:connected_conflict) do
    one = [:trap, {:register, "k"}, :quiet] ++ told()
    {:all, true, [one, one, one]}
  end

  # what a client that registered "k" knows: the exit signal it was
  # sent, whose claims its shard has, whom its shard names
  def told, do: [:signal, :claims, :read]

  def steps(name, times \\ {1, 2, 3}) do
    {shape, auto, steps} = scenario(name)
    {links(shape), auto, formed(shape, steps, times)}
  end
end
