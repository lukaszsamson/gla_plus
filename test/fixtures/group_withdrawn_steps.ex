# The scenarios of test/step125_group_repair_paths_test.exs, item 1, as
# data: what the client of each of two nodes does, for the model
# (Fix.GroupWithdrawn.client/3) and for two real nodes
# (Fix.GroupWithdrawnPeer). No code of a model.
#
# The nodes have no link. The left client (a) registers "k"; the right
# one (b) registers it later and unregisters it. Then the link is made
# and both are read. Two things differ between the scenarios: the
# journal's length (`replicated_oplog_max_entries`) and whether another
# process of the right node joins the group "other" and leaves it.
defmodule Fix.GroupWithdrawnSteps do
  # :journal        two records are kept, and two were written: a asks for
  #                 record 1 and is sent the journal
  # :snapshot       two are kept and four were written: record 1 is gone,
  #                 and a is sent a snapshot
  # :long_journal   the steps of :snapshot with the default journal, which
  #                 has all four
  def names, do: [:journal, :snapshot, :long_journal]

  def max_entries(:long_journal), do: 65_536
  def max_entries(_name), do: 2

  # {steps of a, steps of b}. Both shards are started by 100. "k" is
  # registered by a at 1000 and by b at 1100, and taken back at 1200;
  # "other" at 1300; the link is made at 2000; a is read at 3000 and b at
  # 3100.
  #
  #   {:start, time}   Group is started (in the model: the shard of the
  #                    node, whose `System.system_time/0` is `time`)
  #   :other           another process joins "other", leaves it
  #                    and ends
  #   :paths           how this node was repaired: {snapshots installed,
  #                    runs of journal records applied}
  # and those of Fix.GroupThree.client/2.
  def steps(name) do
    other = if name == :journal, do: [], else: [:other]

    {[:trap, {:start, 1}, {:sleep, 1000}, {:register, "k"}, {:sleep, 1000}] ++
       [{:heal, :b}, {:sleep, 1000}] ++ told(),
     [:trap, {:sleep, 100}, {:start, 2}, {:sleep, 1000}, {:register, "k"}, {:sleep, 100}] ++
       [{:unregister, "k"}, {:sleep, 100}] ++ other ++ [{:sleep, 1800}] ++ told()}
  end

  defp told, do: [:signal, :claims, :read, :paths]
end
