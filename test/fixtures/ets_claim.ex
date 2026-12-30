defmodule Fix.EtsClaim do
  def claim do
    :ets.new(:gla_claim, [:named_table, :private])
    :new
  rescue
    ArgumentError -> :taken
  end

  def release, do: :ets.delete(:gla_claim)

  def owner(other) do
    :new = claim()
    send(other, :ready)
    release()
  end

  def retry do
    receive do: (:ready -> {claim(), claim()})
  end

  def reclaim(other) do
    owner(other)
    claim()
  end

  def compete do
    receive do: (:ready -> claim())
  end

  def briefly do
    case claim() do
      :new -> release()
      :taken -> false
    end
  end
end
