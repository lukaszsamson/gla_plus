defmodule Fix.InnerStubs do
  @moduledoc false
  def result(v), do: v.result.c1
  def never(_), do: false

  # --- the functions put in the place of the library's
  def same(l), do: l
  def same(_, l), do: l
  def nothing(_, _), do: :ok
  def zero(_), do: 0
  def seven(_, _), do: 7
  def info(_pid, _item), do: {:registered_name, :stubbed}
  def no_member(_, _), do: false
  def none(_), do: :none
  def told(x), do: {:told, x}
  def told(x, _), do: {:told, x}
  def init(_), do: {:ok, :from_stub}
  def no_match(_, _, _), do: :nomatch
  def steps(x), do: GlaPlus.Model.choose([x, :other])

  # --- the code that is checked
  def sort, do: Enum.sort([2, 1])
  def sort_captured, do: Enum.map([[2, 1]], &Enum.sort/1)
  def sort_computed, do: apply(Enum, :sort, same([[2, 1]]))
  def in_list, do: Enum.member?([1, 2], 1)
  def turned, do: Enum.reverse([1, 2, 3])
  def fold, do: :maps.fold(fn k, _, acc -> [k | acc] end, [], %{a: 1})
  def trimmed, do: String.trim_leading(same(" a"))

  def each do
    me = self()
    Enum.each([1, 2], fn x -> send(me, x) end)

    receive do
      x -> x
    after
      0 -> :none
    end
  end

  def inform, do: Process.info(self(), :registered_name)
  def match, do: Regex.run(~r/b/, "abc")
  def ask(x), do: {:asked, x}
  def call_computed, do: call(same(__MODULE__))
  defp call(mod), do: mod.ask(1)

  def called do
    {:ok, pid} = GenServer.start_link(__MODULE__.Server, 1)
    GenServer.call(pid, :get)
  end

  defmodule Server do
    def init(x), do: {:ok, x}
    def handle_call(:get, _, x), do: {:reply, x, x}
  end

  # --- modules given in ebin:
  def length_of, do: String.length(same("abc"))
  @compile {:no_warn_undefined, {String, :mine, 0}}
  def both, do: {String.length(same("abc")), String.upcase(same("abc")), String.mine()}
  def sum, do: {:lists.sum([1, 2]), Enum.sum([1, 2]), :lists.reverse([1, 2])}
  def set, do: MapSet.new([2, 1])
  def started, do: GenServer.start(__MODULE__.Server, 1)
  def groups, do: :pg.which_groups()
end
