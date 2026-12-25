defmodule Fix.Shorter do
  def run do
    case GlaPlus.Model.choose([:short, :long]) do
      :short ->
        :ok

      :long ->
        send(self(), :one)
        send(self(), :two)
        send(self(), :three)
    end

    exit(:boom)
  end
end
