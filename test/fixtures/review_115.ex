defmodule Fix.Review115 do
  # nine integers without :positive, and whether the ninth is positive
  # (on the BEAM: false, they are negative for longer than a run lasts)
  def ninth do
    for _ <- 1..8, do: :erlang.unique_integer([:monotonic])
    :erlang.unique_integer([:monotonic]) > 0
  end

  def second do
    :erlang.unique_integer([:monotonic])
    :erlang.unique_integer([:monotonic]) < 0
  end

  def many_positive(n) do
    for _ <- 1..n, do: :erlang.unique_integer([:positive])
    :ok
  end

  # reasons that are the model's own words for "ended with its node" and
  # "not started yet"
  def ends_as_downed, do: exit(:"$nodedown")
  def ends_as_unborn, do: exit(:"$unborn")
  def ends_badly, do: exit(:nodedown)
end
