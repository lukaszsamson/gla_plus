defmodule Fix.Membership222 do
  @moduledoc false
  # Functions with which Laws.membership_consistent/4 has nothing to compare
  # (step 222), beside those of Fix.Membership221.

  def no_news(_view, _watcher), do: nil
  def no_members(_view, _watcher), do: nil
  def never(_view), do: false
  def always(_view), do: true

  # no snapshot, or no membership, in the runs in which bob is told :late
  def news_unless_late(view, watcher),
    do: if(late?(view), do: nil, else: Fix.Membership221.news(view, watcher))

  defp late?(view), do: view.result.bob == {:ok, :late}

  # the link goes and does not come back
  def cut(node), do: Node.disconnect(node)

  def either, do: GlaPlus.Model.choose([:late, :early])
end
