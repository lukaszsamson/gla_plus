# The scenarios of test/step101_group_node_restart_test.exs as data:
# what the client of each node does, for the model
# (Fix.GroupNodeRestart.client/3) and for real nodes
# (Fix.GroupNodeRestartPeer). No code of a model.
#
# The nodes are a and b (and c). b is the node that stops; the client
# of the node it is when it has started again is b2 (a process of
# `restart:`).
defmodule Fix.GroupNodeRestartSteps do
  # A client's steps from the moments they are done at: `[{ms, step}]`
  # in order, several steps at one moment one after the other. `from`
  # is the moment the client starts at.
  def timeline(moments, from \\ 0) do
    {steps, _now} =
      Enum.reduce(moments, {[], from}, fn {at, step}, {steps, now} ->
        true = at >= now
        {steps ++ if(at > now, do: [{:sleep, at - now}], else: []) ++ [step], at}
      end)

    steps
  end

  # How the shards come to know each other, as in step 98, one after
  # the other:
  #
  #   :pair   a's shard starts at 0, b's at 100 with the link a - b
  #           there: it asks a's shard (replica.ex:451), and that
  #           handshake has one end. The clients' own steps begin at
  #           1000.
  #   :line   three nodes with a - b and b - c: a's shard starts at 0,
  #           b's at 100, c's at 1100. The steps begin at 3000.
  #   :all    the same, and a - c is made at 2000 (`Node.connect/1`).
  #   :quick  as :pair, and the steps begin at 200 (for a scenario that
  #           has to end before the shards' third anti-entropy turn).
  def links(shape) when shape in [:pair, :quick], do: [{:a, :b}]
  def links(_shape), do: [{:a, :b}, {:b, :c}]

  defp begin(:pair), do: 1000
  defp begin(:quick), do: 200
  defp begin(_shape), do: 3000

  defp starts(shape) when shape in [:pair, :quick], do: [0, 100]
  defp starts(_shape), do: [0, 100, 1100]

  # `{:start, time, counter}`: what `System.system_time/0` is in the
  # shard (1, 2 and 4 on a, b and c; 3 on the node b that has started
  # again), and the integer of its generation
  # (`WireProtocol.new_generation/0` is `{System.unique_integer([:monotonic,
  # :positive]), make_ref()}`. The integers of two VMs say nothing of
  # which ran first: on the real nodes the node that started again had
  # the integer it had before, 2 and 2; the test says "not a greater
  # one").
  #
  # `counters`: the integers of the generations of the old b and of the
  # new one (every other shard has 1).
  def steps(name, {old, new} \\ {1, 1}) do
    {shape, auto, born, clients} = scenario(name)
    {[a | others], [b2]} = Enum.split(clients, -1)
    begin = begin(shape)
    a = if shape == :all, do: [{2000 - begin, {:heal, :c}} | a], else: a

    first =
      for {moments, at, {time, counter}} <-
            Enum.zip([[a | others], starts(shape), [{1, 1}, {2, old}, {4, 1}]]) do
        timeline([{at, {:start, time, counter}} | Enum.map(moments, &shift(&1, begin))])
      end

    b2 =
      b2
      |> Enum.map(fn
        {at, :start} -> {at, {:start, 3, new}}
        moment -> moment
      end)
      |> Enum.map(&shift(&1, begin))
      |> timeline((born || 0) + begin)

    {links(shape), auto, first ++ [b2]}
  end

  defp shift({at, step}, by), do: {at + by, step}

  # the scenarios that real nodes do, on two nodes and on three
  def names do
    [:stops, :again, :registers_again, :registers_on_a, :apart, :apart_registers] ++
      [:joins_at_once, :joins_before_shard, :parted, :held, :held_registers]
  end

  def names3, do: [:three, :three_line]

  # ... and those of test/step102_group_shard_node_restart_test.exs
  def shard_names, do: [:shard_told, :shard_not_told]

  # {how the shards are formed, auto_connect, the moment b starts again,
  #  the steps of a, b, (c,) and b2}
  # (the moments: from the end of the formation, on one clock for all)

  # a and b are members, "k" is b's. b stops at 1000. a is read before
  # and after: b's member, registration and claim are gone, a's shard
  # has no peer and no generation of b.
  def scenario(:stops) do
    {:pair, true, nil,
     [
       [
         {0, {:join, "room"}},
         {500, :read},
         {1000, {:stop, :b}},
         {1500, :read},
         {1500, :peers},
         {1500, {:authority, :b}}
       ],
       [{100, {:join, "room"}}, {200, {:register, "k"}}],
       []
     ]}
  end

  # b is stopped at the moment its client joins (1000): at any moment
  # of the join. Read on a at 2000.
  def scenario(:stops_mid_join) do
    {:pair, true, nil,
     [
       [{0, {:join, "room"}}, {1000, {:stop, :b}}, {2000, :read}, {2000, :peers}],
       [{1000, {:join, "room"}}],
       []
     ]}
  end

  # The same, and b starts again at 2000 (a shard with empty tables and
  # a generation of its own, no link). a makes the link at 3000. Read
  # at 2500 on b2 (alone), at 3500 and 3600 (a's member is on b2;
  # nothing of the old b anywhere); b2 joins at 4000; read at 4500 and
  # 4600.
  def scenario(:again) do
    {:pair, true, 2000,
     [
       [
         {0, {:join, "room"}},
         {500, :read},
         {1000, {:stop, :b}},
         {1500, :read},
         {2000, {:start_node, :b}},
         {3000, {:heal, :b}},
         {3500, :read},
         {3500, :peers},
         {4500, :read}
       ],
       [{100, {:join, "room"}}, {200, {:register, "k"}}],
       [
         {2000, :start},
         {2500, :read},
         {3600, :read},
         {3600, :peers},
         {4000, {:join, "room"}},
         {4600, :read}
       ]
     ]}
  end

  # A join on the node that has started again, made at the moment the
  # link comes back: b2 makes the link and joins, one after the other
  # with nothing between. Read 1000 later on both.
  def scenario(:joins_at_once) do
    {:pair, true, 2000,
     [
       [
         {1000, {:stop, :b}},
         {2000, {:start_node, :b}},
         {4000, :read},
         {4000, :peers},
         {4000, {:authority, :b}}
       ],
       [{100, {:join, "room"}}],
       [{2000, :start}, {3000, {:heal, :a}}, {3000, {:join, "room"}}, {4100, :read}]
     ]}
  end

  # The same with the link made before Group is started on the node (a
  # node that connects when it boots and starts its applications
  # after): the new shard asks a's when it starts, as b's did at the
  # formation, and b2 joins at once.
  def scenario(:joins_before_shard) do
    {:pair, true, 2000,
     [
       [
         {1000, {:stop, :b}},
         {2000, {:start_node, :b}},
         {4000, :read},
         {4000, :peers},
         {4000, {:authority, :b}}
       ],
       [{100, {:join, "room"}}],
       [{2500, {:heal, :a}}, {3000, :start}, {3000, {:join, "room"}}, {4100, :read}]
     ]}
  end

  # The same in less time, for a search with two anti-entropy turns
  # (a's shard has its first at 1000 from its start, the new shard at
  # 1000 from its own, which is 1500): b stops at 100 and starts at
  # 200; the link at 250; the shard and the join at 300. Read at 1500
  # and 1600 (1700 and 1800 from a's start).
  def scenario(:joins_before_shard_quick) do
    {:quick, true, 200,
     [
       [
         {100, {:stop, :b}},
         {200, {:start_node, :b}},
         {1500, :read},
         {1500, :peers},
         {1500, {:authority, :b}}
       ],
       [{0, {:join, "room"}}],
       [{250, {:heal, :a}}, {300, :start}, {300, {:join, "room"}}, {1600, :read}]
     ]}
  end

  # "k" is the old b's. b stops and starts; b2 registers "k" at 2500,
  # before there is a link; the link at 3000. Both name b2, with its
  # claim only, and b2 is sent nothing.
  def scenario(:registers_again) do
    {:pair, true, 2000,
     [
       [
         {500, :read},
         {1000, {:stop, :b}},
         {1500, :read},
         {2000, {:start_node, :b}},
         {3000, {:heal, :b}},
         {3500, :read}
       ],
       [{100, {:register, "k"}}],
       [{2000, :trap}, {2000, :start}, {2500, {:register, "k"}}, {3600, :signal}, {3600, :read}]
     ]}
  end

  # "k" is the old b's, registered with the time 2. b stops; a registers
  # "k" at 1500, with the time 1: earlier than the registration of the
  # node that is gone. b starts again and the link is made. a keeps "k"
  # on both nodes and is sent nothing: nothing of the old b is decided
  # against a's registration.
  def scenario(:registers_on_a) do
    {:pair, true, 2000,
     [
       [
         {0, :trap},
         {500, :read},
         {1000, {:stop, :b}},
         {1500, {:register, "k"}},
         {2000, {:start_node, :b}},
         {3000, {:heal, :b}},
         {3500, :signal},
         {3500, :read}
       ],
       [{100, {:register, "k"}}],
       [{2000, :start}, {3600, :read}]
     ]}
  end

  # b stops while a and b have no link: a takes the link at 1000 (and
  # has nothing of b from then), b stops at 2000 and starts at 3000,
  # the link is made at 4000. b2 joins at 3500, before the link.
  def scenario(:apart) do
    {:pair, true, 3000,
     [
       [
         {0, {:join, "room"}},
         {500, :read},
         {1000, {:part, :b}},
         {1500, :read},
         {1500, {:authority, :b}},
         {2000, {:stop, :b}},
         {3000, {:start_node, :b}},
         {4000, {:heal, :b}},
         {4500, :read}
       ],
       [{100, {:join, "room"}}, {1600, :read}],
       [{3000, :start}, {3500, {:join, "room"}}, {4600, :read}]
     ]}
  end

  # While apart: a registers "k" (the time 1, the earlier one), then b
  # registers it (the time 2), both answered :ok; on real nodes, where
  # the time is the node's clock, a's is the earlier one too. b stops and starts
  # while apart; the link is made. The registration of the node that is
  # gone is in nobody's journal: a keeps "k" and is sent nothing. (With
  # no stop a would be sent the signal when the link is made: the later
  # time keeps the key, step 94.)
  def scenario(:apart_registers) do
    {:pair, true, 3000,
     [
       [
         {0, :trap},
         {1000, {:part, :b}},
         {1200, {:register, "k"}},
         {2000, {:stop, :b}},
         {3000, {:start_node, :b}},
         {4000, {:heal, :b}},
         {4500, :signal},
         {4500, :read}
       ],
       [{1600, {:register, "k"}}, {1700, :read}],
       [{3000, :start}, {4600, :read}]
     ]}
  end

  # No stop: a takes the link at 1000 and makes it at 2000. (For a
  # mutant that a stop finds and this does not.)
  def scenario(:parted) do
    {:pair, true, nil,
     [
       [
         {0, {:join, "room"}},
         {500, :read},
         {1000, {:part, :b}},
         {1500, :read},
         {2000, {:heal, :b}},
         {2500, :read},
         {2500, :peers},
         {3000, {:leave, "room"}},
         {3500, :read}
       ],
       [{100, {:join, "room"}}, {1600, :read}, {2600, :read}, {3600, :read}],
       []
     ]}
  end

  # (No test: the search did not end in 23 minutes. `:held` is this
  # with a shard that is behind because it is busy.)
  # Everything at one moment: a's shard has frames of the old b waiting
  # while b stops, starts and has its link again. a joins at 975, which
  # b's shard acknowledges 25 ms later; at 1000 b joins too (two frames
  # for a's shard, the second behind the first), a stops b and starts
  # it, and b2 starts its shard and makes the link. Among the runs are
  # those in which a's shard takes the first frame with the second
  # still waiting, and its priority turn then takes the news of the
  # node (`nodedown`, `nodeup`) and the new shard's `peer_connect` and
  # hello before the second frame, a join of the old b.
  def scenario(:behind) do
    {:pair, true, 1000,
     [
       [
         {975, {:join, "room"}},
         {1000, {:stop, :b}},
         {1000, {:start_node, :b}},
         {2000, :read},
         {2000, :peers}
       ],
       [{1000, {:join, "room"}}],
       [{1000, :start}, {1000, {:heal, :a}}, {2100, :read}, {2100, :peers}]
     ]}
  end

  # a's shard is busy while b stops, starts and has its link again: it
  # takes nothing from 800 to 1500. a joins at 790, which b's shard
  # acknowledges 25 ms later: a frame for a's shard. b joins "room" at
  # 1000 (the first record of its journal): a second frame. a stops b
  # at 1200 and starts it at 1300; b2 starts its shard and makes the
  # link at 1400. When a's shard goes on it takes the first frame, and
  # then, before the second, the news of the node (`nodedown`,
  # `nodeup`) and what the new shard has sent by then (its priority
  # turn): the join of the old b is taken after the node is known to be
  # gone, in some runs after the new shard's hello.
  def scenario(:held) do
    {:pair, true, 1300,
     [
       [
         {790, {:join, "room"}},
         {800, {:hold, 700}},
         {1200, {:stop, :b}},
         {1300, {:start_node, :b}},
         {2500, :read},
         {2500, :peers}
       ],
       [{1000, {:join, "room"}}],
       [{1300, :start}, {1400, {:heal, :a}}, {2600, :read}, {2600, :peers}]
     ]}
  end

  # The same with registrations. a joins at 540 and its shard takes
  # nothing from 550 to 1500 (b's acknowledgement waits). At 800 a
  # process of a asks to register "k": the request waits in the shard's
  # mailbox. At 900 b registers "k", with the time 2, later than a's 1
  # (the first record of b's journal): a third message for a's shard. b
  # stops at 1200 and starts at 1300, the link at 1400. When a's shard
  # goes on it takes the acknowledgement, then the news of the node,
  # then a's request, which is answered :ok ("k" is free on a), and
  # after that the registration of the old b: a record of a node that
  # is gone, with the later time, taken when a's registration is there.
  def scenario(:held_registers) do
    {:pair, true, 1300,
     [
       [
         {540, {:join, "room"}},
         {550, {:hold, 950}},
         {800, {:helper, {:register, "k"}}},
         {1200, {:stop, :b}},
         {1300, {:start_node, :b}},
         {2500, :helper_answer},
         {2500, :helper_signal},
         {2500, :read},
         {2500, :peers}
       ],
       [{900, {:register, "k"}}],
       [{1300, :start}, {1400, {:heal, :a}}, {2600, :read}, {2600, :peers}]
     ]}
  end

  # Three nodes, every one linked to every other; a, b and c are
  # members. a stops b at 1000 and starts it at 2000. b2 makes its link
  # to a at 3000 and to c at 4000, and joins at 5000.
  def scenario(:three) do
    {:all, true, 2000,
     [
       [
         {0, {:join, "room"}},
         {1000, {:stop, :b}},
         {1500, :read},
         {2000, {:start_node, :b}},
         {3500, :read},
         {5500, :read}
       ],
       [{100, {:join, "room"}}, {500, :read}],
       [{200, {:join, "room"}}, {1600, :read}, {3600, :read}, {5600, :read}],
       [
         {2000, :start},
         {3000, {:heal, :a}},
         {3700, :read},
         {4000, {:heal, :c}},
         {4500, :read},
         {5000, {:join, "room"}},
         {5700, :read}
       ]
     ]}
  end

  # Three nodes with a - b and b - c and no a - c link, and none made
  # by a send (`auto_connect: false`). a and c are members; b has both.
  # a stops b at 1000 and starts it at 2000; b2 makes its links at 3000
  # and 4000 and joins at 5000.
  def scenario(:three_line) do
    {:line, false, 2000,
     [
       [
         {0, {:join, "room"}},
         {1000, {:stop, :b}},
         {1500, :read},
         {2000, {:start_node, :b}},
         {5500, :read}
       ],
       [{500, :read}],
       [{200, {:join, "room"}}, {1600, :read}, {5600, :read}],
       [
         {2000, :start},
         {3000, {:heal, :a}},
         {3700, :read},
         {4000, {:heal, :c}},
         {4500, :read},
         {5000, {:join, "room"}},
         {5700, :read}
       ]
     ]}
  end

  # Step 102: a's shard is started again while b is away. a and b are
  # members and "k" is b's. b stops at 1000; at 1100 a's shard is lost
  # and at 1200 a shard is started in its place, with the tables of the
  # first (`:lose_shard`, `:shard_again`: Fix.GroupShardNodeRestart for
  # the model, Fix.GroupNodeRestartPeer for real nodes). The shard that
  # is lost had been told `nodedown`. b starts again at 2000, b2 joins
  # and registers "k", and a makes the link at 3000. Read on a at 800,
  # 1500 and 3500, on b2 at 3600.
  def scenario(:shard_told) do
    {:pair, true, 2000,
     [
       [
         {0, {:join, "room"}},
         {800, :read},
         {1000, {:stop, :b}},
         {1100, :lose_shard},
         {1200, :shard_again}
       ] ++ shard_reads(),
       [{100, {:join, "room"}}, {200, {:register, "k"}}],
       shard_b2()
     ]}
  end

  # The same with a's shard lost at 1000, before b stops at 1100: no
  # shard of a is told `nodedown` (the one that is lost is not told, or
  # is told and is lost with it; the one that is started at 1200 was
  # not there).
  def scenario(:shard_not_told) do
    {:pair, true, 2000,
     [
       [
         {0, {:join, "room"}},
         {800, :read},
         {1000, :lose_shard},
         {1100, {:stop, :b}},
         {1200, :shard_again}
       ] ++ shard_reads(),
       [{100, {:join, "room"}}, {200, {:register, "k"}}],
       shard_b2()
     ]}
  end

  # (Model only.) shard_not_told, and then the lease a's new shard gave
  # the old b ends: a turn of the anti-entropy timer of a's shard at
  # 4000 with its clock at 16 s (the lease is 15 s from the shard's
  # start, which is at 0 on that clock), a turn of the new b's shard at
  # 4100 and one more of a's at 4200. Read at 4500 and 4600.
  def scenario(:shard_not_told_lease) do
    {shape, auto, born, [a, b, b2]} = scenario(:shard_not_told)

    {shape, auto, born,
     [
       a ++
         [
           {4000, {:turn, 16_000}},
           {4200, {:turn, 16_000}},
           {4500, :read},
           {4500, :peers},
           {4500, {:authority, :b}}
         ],
       b,
       b2 ++ [{4100, {:turn, 0}}, {4600, :signal}, {4600, :read}, {4600, :peers}]
     ]}
  end

  defp shard_reads do
    [
      {1500, :read},
      {1500, :peers},
      {1500, {:authority, :b}},
      {2000, {:start_node, :b}},
      {3000, {:heal, :b}},
      {3500, :read},
      {3500, :peers},
      {3500, {:authority, :b}}
    ]
  end

  defp shard_b2 do
    [
      {2000, :trap},
      {2000, :start},
      {2500, {:join, "room"}},
      {2600, {:register, "k"}},
      {3600, :signal},
      {3600, :read},
      {3600, :peers}
    ]
  end
end
